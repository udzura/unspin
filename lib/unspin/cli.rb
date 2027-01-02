# frozen_string_literal: true

require_relative "boot_log"
require_relative "vm"
require_relative "instance"

module Unspin
  VERSION = "0.4.0"

  class CLI
    HELP = <<~TEXT
      Usage: unspin COMMAND [OPTIONS]
      Instance commands accept --target NAME after COMMAND (UNSPIN_VM or default).
        ps [--json]     List running and stopped instances
        init            Write a sample Unfile in the current directory
        install-skill [--global] [--agent codex|claude-code]
                          Install for both agents here or use --global for your home directory
        validate [--template NAME]    Check the Unfile or a specific template
        prepare [--kernel default|smp|ebpf]   Prepare an Alpine kernel without starting a VM
        up [--template NAME] [--name NAME] [--kernel default|smp|ebpf] [--quiet] [--fast-provision]
                          Start an instance. Reuse provisioned state for a new VM with --fast-provision
        restart [--kernel default|smp|ebpf] [--quiet]   Reboot, preserving the disk
        snapshot NAME   Save the running VM and keep it running
        snapshots [--long | --json]   List shared snapshots
        snapshot --delete NAME   Permanently remove a saved state
        restore NAME    Replace the VM and its disk with the saved state
        fork NAME [--name INSTANCE] [--forward HOST:GUEST]   Start a new instance
        fork NAME DIR [--forward HOST:GUEST]    Start a copy in a new directory
        destroy, delete, rm [--force]
                        Stop the VM and permanently remove its disk, logs and ps entry
        logs [--host]   Print the last boot log or the host diagnostics
        doctor          Check the installation and cached images offline
        status          Show the state of one instance
        ports [--json]  Show TCP forwards and guest IPv4 listeners
        stats [--json] [--watch]  Show guest resource usage once or every second
        memory-inspect [--json] [--watch]  Show host, guest and runtime memory
        console         Enter the guest shell (exit logs out, Ctrl+] detaches)
        cp SRC DST      Copy one file (prefix the guest path with :/)
        exec [-i] [--user USER] [--] CMD ...    Run a guest command over vsock
        sudo [-i] [--] CMD ...                 Run as guest root
                          -i forwards stdin through EOF
        provision [--target NAME]    Run this Unfile's provisioners again
        provision --snapshot NAME [--template NAME]    Provision a fresh VM and save it
        halt, stop      Sync and power down the guest. Keep the instance in ps
    TEXT

    ALIASES = {"stop" => "halt", "delete" => "destroy", "rm" => "destroy"}.freeze

    def run(args)
      invoked = args.shift
      command = ALIASES.fetch(invoked, invoked)
      if command == "install-skill"
        require_relative "skill"
        return Skill.install(args)
      end
      if command == "provision" && args.include?("--snapshot")
        return provision_snapshot(args)
      end
      select_instance(command, args)
      if command == "ps"
        raise ArgumentError, "usage: unspin ps [--json]" unless args.empty? || args == ["--json"]
        return list_instances(args.first == "--json")
      end
      return ports(args) if command == "ports"
      return stats(args) if command == "stats"
      return memory_inspect(args) if command == "memory-inspect"
      if command == "up" && (index = args.index("--fast-provision"))
        args.delete_at(index)
        fast = true
      end
      quiet = %w[up restart].include?(command) && args.first == "--quiet"
      force = command == "destroy" && args.first == "--force"
      host_log = command == "logs" && args.first == "--host"
      args.shift if quiet || force || host_log
      if %w[snapshot snapshots restore fork].include?(command)
        require_relative "snapshots"
        return snapshot_command(command, args)
      end
      if !%w[exec sudo cp].include?(command) && !args.empty?
        raise ArgumentError, "unexpected arguments. See unspin --help"
      end
      case command
      when nil, "help", "-h", "--help"
        puts HELP
      when "version", "--version", "-v"
        puts "unspin #{VERSION}"
      when "init"
        File.open("Unfile", File::WRONLY | File::CREAT | File::EXCL, 0o644) do |file|
          file.write(BUNDLED ? BUNDLED_UNFILE : File.read(File.join(ROOT, "examples/alpine/Unfile")))
        end
        puts "Created Unfile. Review it, then run unspin up."
      when "validate"
        config = Unspin.read_config(@template || "default", validate: !@template)
        puts "Valid Unfile (#{config['image']}, kernel #{config['kernel']}, #{config['scripts'].size} provisioners)"
      when "doctor"
        require_relative "doctor"
        return Doctor.new.run
      when "logs"
        return logs(host_log ? @instance.log : @instance.boot_log)
      when "prepare"
        path = VM.prepare(kernel: @kernel || "default") { |message| warn message }
        puts "Ready to boot with #{path}"
      when "__serve"
        require_relative "server"
        return Server.new.run
      when "up", "restart"
        return fast_provision(quiet) if fast
        if command == "restart" && @instance.name != "default" && !@instance.metadata
          raise ArgumentError, "unknown instance #{@instance.name}. Use up --name to create it"
        end
        return start(quiet, restart: command == "restart")
      when "destroy"
        return destroy(invoked, force)
      when "status", "console", "exec", "sudo", "cp", "provision", "halt"
        return client(command, args)
      else
        raise ArgumentError, "unknown command #{command}. See unspin --help"
      end
      0
    end

    private

    TARGETS = %w[status stats ports memory-inspect logs restart halt destroy exec sudo cp console provision snapshot restore].freeze

    # Leave guest arguments untouched, even if they look like unspin flags.
    def select_instance(command, args)
      target = TARGETS.include?(command) && !(command == "snapshot" && args.include?("--delete"))
      allowed = target ? ["--target"] : []
      allowed = ["--template", "--name"] if command == "up"
      allowed = ["--template"] if command == "validate"
      allowed = ["--name"] if command == "fork"
      allowed << "--kernel" if %w[up restart prepare].include?(command)
      flags = {}
      i = 0
      while i < args.size && !allowed.empty?
        arg = args[i]
        break if arg == "--"
        if allowed.include?(arg)
          raise ArgumentError, "duplicate #{arg}" if flags.key?(arg)
          args.delete_at(i)
          value = args.delete_at(i)
          flags[arg] = if arg == "--kernel"
            raise ArgumentError, "missing value for --kernel" unless value
            Config.kernel_name(value)
          else
            Unspin.identifier(value, arg == "--template" ? "template" : "instance")
          end
        elsif %w[exec sudo].include?(command)
          break unless arg.start_with?("-")
          i += arg == "--user" ? 2 : 1
        else
          i += 1
        end
      end
      @template = flags["--template"]
      @kernel = flags["--kernel"]
      @named_fork = command == "fork" && flags.key?("--name")
      name = flags["--name"] || flags["--target"]
      name ||= ENV["UNSPIN_VM"] if target || command == "up"
      @instance = Instance.new(name || "default")
    end

    def check_template(info)
      if info && @template && info["template"] != @template
        raise ArgumentError, "#{@instance.name} already uses template #{info['template']}"
      end
    end

    def instance_config(provision: false)
      info = @instance.metadata
      check_template(info)
      template = @template || (info && info["template"]) || "default"
      if !provision && info && info["boot"]
        boot = info.fetch("boot")
        config = Config.from_settings(boot, boot.fetch("forwards")).settings(kernel: @kernel)
        return config.merge("template" => template, "from" => info["from"], "detached" => true)
      end
      # Only a CLI selection overrides subsequent edits to the template.
      override = @kernel
      override ||= info.fetch("kernel") if info && info["kernel_override"]
      config = Unspin.read_config(template, kernel: override).merge("template" => template)
      config["kernel_override"] = true if override
      config
    end

    def list_instances(json)
      rows = Instance.list
      if json
        puts JSON.generate(rows)
      else
        table = [%w[NAME TEMPLATE KERNEL STATE FROM PORTS]]
        rows.each do |row|
          ports = row["ports"].map { |host, guest| "#{host}:#{guest}" }
          table << [row["name"], row["template"], row["kernel"], row["state"], row["from"] || "-",
                    ports.empty? ? "-" : ports.join(",")]
        end
        print_table(table)
      end
      0
    end

    def ports(args)
      unless args.empty? || args == ["--json"]
        raise ArgumentError, "usage: unspin ports [--target NAME] [--json]"
      end

      output = control_output("ports")
      if args.first == "--json"
        puts output
      else
        rows = JSON.parse(output).fetch("ports")
        if rows.empty?
          puts "No IPv4 TCP forwards or listeners for #{@instance.name}."
          return 0
        end
        table = [%w[HOST GUEST STATE]]
        rows.each do |row|
          host = row["host_port"] ? "#{row.fetch('host_address')}:#{row['host_port']}" : "-"
          port = row.fetch("guest_port")
          addresses = row.fetch("listen_addresses")
          guest = addresses.empty? ? port.to_s : addresses.map { |ip| "#{ip}:#{port}" }.join(", ")
          state = row.fetch("state")
          table << [host, guest, state == "listening" ? "LISTEN" : state.upcase.tr("_", " ")]
        end
        print_table(table)
      end
      0
    end

    def memory_inspect(args)
      check_report_options("memory-inspect", args)
      require_relative "memory_report"
      report_loop(args) do |json|
        output = control_output("memory-inspect")
        json ? output : MemoryReport.rows(JSON.parse(output))
      end
    end

    def stats(args)
      check_report_options("stats", args)
      require_relative "stats"
      previous = Stats.parse(control_output("stats"))
      report_loop(args, wait_first: true) do |json|
        current = Stats.parse(control_output("stats"))
        report = Stats.new(@instance.name, previous, current).report
        previous = current
        json ? JSON.generate(report) : [Stats::HEADER, Stats.row(report)]
      end
    end

    def check_report_options(command, args)
      unless args.uniq == args && (args - %w[--json --watch]).empty?
        raise ArgumentError, "usage: unspin #{command} [--target NAME] [--json] [--watch]"
      end
    end

    # Guest rates need a baseline interval. VM memory is a point-in-time
    # sample, so its first report can be printed immediately.
    def report_loop(args, wait_first: false)
      watch = args.include?("--watch")
      json = args.include?("--json")
      terminal = watch && !json && STDOUT.tty? && ENV["TERM"] != "dumb"
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC) if wait_first
      redraw = 0
      previous_size = nil
      loop do
        # Include command and rendering time in the next one-second interval.
        if started
          delay = started + 1.0 - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          sleep delay if delay.positive?
        end
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        output = yield json
        begin
          if json
            puts output
          else
            size = STDOUT.winsize if terminal
            print "\e[#{redraw}A\e[J" if redraw.positive? && previous_size == size
            width = print_table(output)
            redraw = terminal && output.size < size.first && width < size.last ? output.size : 0
            previous_size = size
          end
          STDOUT.flush
        rescue Errno::EPIPE
          raise unless watch
          break # A downstream consumer such as head has enough samples.
        end
        break unless watch
      end
      0
    end

    def control_output(command)
      require "stringio"
      socket = @instance.connect if @instance.directory?
      raise "instance #{@instance.name} is stopped" unless socket
      output = StringIO.new
      code = request(socket, command, {}, output: output)
      raise "cannot read #{command} for #{@instance.name}" unless code.zero?
      output.string
    ensure
      socket&.close
    end

    def print_table(rows)
      widths = rows.first.each_index.map { |i| rows.map { |row| row[i].size }.max }
      rows.each do |row|
        puts row.each_index.map { |i| row[i].ljust(widths[i]) }.join("  ").rstrip
      end
      widths.sum + 2 * (widths.length - 1)
    end

    def logs(path)
      raise "no log at #{path}. Run unspin up first" unless @instance.directory?
      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        stat = file.stat
        raise "expected a private regular log" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
        while (chunk = file.read(16_384))
          STDOUT.write(chunk)
        end
      end
      0
    rescue Errno::ENOENT
      raise "no log at #{path}. Run unspin up first"
    end

    def list_snapshots(args)
      unless args.empty? || args == ["--json"] || args == ["--long"]
        raise ArgumentError, "usage: unspin snapshots [--long | --json]"
      end
      names = Snapshots.list
      if args == ["--json"]
        puts JSON.generate(names.map { |name| Snapshots.describe(name) })
      elsif args == ["--long"] || STDOUT.tty?
        table = [%w[NAME SOURCE TEMPLATE KERNEL BYTES]]
        names.each do |name|
          row = Snapshots.describe(name)
          table << [name, row["source"] || "-", row["template"] || "-", row["kernel"], row["size_bytes"].to_s]
        end
        print_table(table)
      else
        puts names
      end
      0
    end

    # A build has no target, even when UNSPIN_VM selects a running guest.
    def provision_snapshot(args)
      require_relative "snapshot_builder"
      raise ArgumentError, "--snapshot cannot be used with --target" if args.include?("--target")
      options = {}
      args.each_slice(2) do |flag, value|
        unless %w[--snapshot --template].include?(flag) && value && !options.key?(flag)
          raise ArgumentError, "usage: unspin provision --snapshot NAME [--template NAME]"
        end
        options[flag] = value
      end
      name = Snapshots.validate(options["--snapshot"])
      template = Unspin.identifier(options.fetch("--template", "default"), "template")
      config = Unspin.read_config(template).merge("template" => template)
      log = BootLog.new(STDERR)
      builder = SnapshotBuilder.new(config) { |line| log.write(line) }
      ENV.update(VM.environment(gc_full_interval: config.fetch("gc_full_interval")))
      result = builder.build(name)
      log.draw
      print_provision(result)
      puts "saved #{name}" if result.fetch("code").zero?
      result.fetch("code")
    end

    def print_provision(result)
      STDOUT.write(result.fetch("stdout"))
      STDERR.write(result.fetch("stderr"))
    end

    def fast_provision(quiet)
      require_relative "provision_cache"
      check_fast_kernel(@kernel)
      if (info = @instance.metadata)
        check_template(info)
        check_fast_kernel(info.fetch("kernel"))
        if (socket = @instance.connect)
          check_running_kernel(@kernel, info)
          return request(socket, "status", {}, quiet: quiet)
        end
        raise ArgumentError, "instance #{@instance.name} is stopped. Use unspin up --name #{@instance.name} " \
                             "to keep its disk or choose a new --name for --fast-provision"
      end
      @instance.check_unused!
      template = @template || "default"
      config = Unspin.read_config(template, kernel: @kernel).merge("template" => template, "quiet" => quiet)
      check_fast_kernel(config.fetch("kernel"))
      raise ArgumentError, "Debian does not support --fast-provision" if config["image"] == Debian::NAME
      VM.check_build
      VM.check_kernel(config.fetch("kernel"))
      VM.network_options(config)
      ENV.update(VM.environment(gc_full_interval: config.fetch("gc_full_interval")))
      log = BootLog.new(STDERR) unless quiet
      cache = ProvisionCache.new(config) { |line| log&.write(line) }
      cache.with_snapshot do |path, source, message, build|
        log&.draw
        print_provision(build) if build && !quiet
        # Restore even on a miss. Only the destination may bind host ports.
        settings = Config.from_settings(source, config.fetch("forwards")).settings
        settings["cache_status"] = message
        source["from"] = "cache/#{File.basename(path)[0, 12]}"
        start_new_from_snapshot(path, source, settings, quiet: quiet)
      end
    rescue ProvisionCache::BuildFailed => error
      log&.draw
      print_provision(error.result)
      error.result.fetch("code")
    ensure
      socket&.close
    end

    def check_fast_kernel(kernel)
      raise ArgumentError, "smp kernel does not support --fast-provision" if kernel == "smp"
    end

    def check_running_kernel(kernel, info)
      return if !kernel || kernel == info.fetch("kernel")
      raise ArgumentError, "instance #{@instance.name} is running with kernel #{info['kernel']}. " \
                           "Use unspin restart --target #{@instance.name} --kernel #{kernel}"
    end

    def snapshot_command(command, args)
      return list_snapshots(args) if command == "snapshots"
      if command == "snapshot" && args.size == 2 && args.first == "--delete"
        Snapshots.delete(args.last)
        puts "deleted #{args.last}"
        return 0
      end
      return fork_snapshot(args) if command == "fork"
      raise ArgumentError, "usage: unspin #{command} NAME [--target INSTANCE]" unless args.size == 1
      name = Snapshots.validate(args.first)
      info = @instance.metadata
      Snapshots.check_kernel!(info.fetch("kernel")) if info
      return client(command, args) if command == "snapshot"

      path, config = Snapshots.verify(name)
      if info && info.fetch("kernel") != config.fetch("kernel")
        raise ArgumentError, "target uses a different kernel. Fork into a new instance instead"
      end
      if info && info["template"] != config["template"]
        raise ArgumentError, "target uses a different template. Fork into a new instance instead"
      end
      if info && info["boot"]
        # A rollback inside a fork must keep its own port bindings.
        config = Config.from_settings(config, info.fetch("boot").fetch("forwards")).settings.merge(
          "template" => config["template"], "from" => name, "detached" => true
        )
      elsif (info && info["kernel_override"]) || (!info && config.fetch("kernel") != "default")
        # Preserve an explicit selection or a non-default restore to a fresh name.
        config["kernel_override"] = true
      end
      start(false, restart: true, config: config, restore: path)
    end

    def fork_snapshot(args)
      require_relative "fork"
      name = Snapshots.validate(args.shift)
      dir = args.shift if args.first && !args.first.start_with?("-")
      if dir && (@named_fork || dir.empty?)
        raise ArgumentError, "use either a directory or --name INSTANCE"
      end
      @instance.check_unused! unless dir
      path, source = Snapshots.verify(name)
      project = Fork.new(source, args, named: !dir)
      return start_new_from_snapshot(path, source, project.settings) unless dir

      VM.check_build
      VM.check_kernel(project.settings.fetch("kernel"))
      VM.network_options(project.settings)
      project.create(dir)
      Dir.chdir(dir) do
        code = start(false, config: project.settings.merge("template" => "default"), restore: path)
        if code.zero?
          puts "forked #{name} into #{dir}"
        else
          warn "fork failed. See #{File.join(dir, @instance.log)}"
        end
        return code
      end
    end

    # The caller chooses the port policy before creating the new instance.
    def start_new_from_snapshot(path, source, settings, quiet: false)
      config = settings.merge("template" => source.fetch("template"), "from" => source.fetch("from"),
                              "detached" => true, "new_instance" => true)
      start(quiet, config: config, restore: path)
    end

    def start(quiet, restart: false, config: instance_config, restore: nil)
      if !restart && @instance.directory? && (socket = @instance.connect)
        raise "instance #{@instance.name} already exists" if config["new_instance"]
        check_running_kernel(config.fetch("kernel"), @instance.metadata)
        return request(socket, "status", {}, quiet: quiet)
      end
      VM.check_build
      VM.check_kernel(config.fetch("kernel"))
      VM.network_options(config)
      if config["image"] == Debian::NAME
        # Fail before stopping a running target. Guest.prepare checks again
        # in the daemon, and the foreground builder uses that same path.
        Debian.verify_disk!
        VM.guest_archive(VM::DISTRO, Images::DISTRO_SHA256)
      end
      # A new kernel might still need a download or compilation. Keep the
      # current guest reachable until its replacement is ready to boot.
      if restart && (info = @instance.metadata) && info.fetch("kernel") != config.fetch("kernel")
        rootfs = config["image"] == Debian::NAME ? Debian::DISK : VM::ALPINE
        VM.prepare(rootfs: rootfs, kernel: config.fetch("kernel")) { |line| warn line unless quiet }
      end
      @instance.directory?(create: true)
      with_stopped_vm {} if restart
      local, remote = UNIXSocket.pair
      log = File.open(@instance.log, File::WRONLY | File::CREAT | File::APPEND | File::NOFOLLOW, 0o600)
      env = VM.environment(gc_full_interval: config.fetch("gc_full_interval"))
      pid = Process.spawn(env, COMMAND, "__serve", in: remote, out: remote, err: log)
      remote.close
      log.close
      warn BootLog.heading(config.fetch("name"), config.fetch("image")) unless quiet
      local.puts(JSON.generate(config.merge("restore" => restore, "instance" => @instance.name)))
      result = receive(local, quiet: quiet)
      Process.wait(pid) unless result.zero?
      result
    ensure
      socket&.close
      local&.close
      remote&.close
      log&.close
    end

    # Shutdown acknowledges poweroff before the server unlinks its socket.
    # Wait for that server to release the same lock used by a cold boot.
    def with_stopped_vm
      socket = @instance.connect
      if socket
        code = request(socket, "halt", {}, quiet: true)
        raise "failed to halt the VM" unless code.zero?
      end
      flags = File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open(@instance.lock, flags, 0o600) do |lock|
        raise "invalid project lock" unless lock.stat.file? && lock.stat.nlink == 1
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        until lock.flock(File::LOCK_EX | File::LOCK_NB)
          if !socket || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            raise "another VM is starting or running"
          end
          sleep 0.02
        end
        yield
      end
    ensure
      socket&.close
    end

    def destroy(command, force)
      return 0 unless @instance.directory?
      unless force
        raise "#{command} needs confirmation. Pass --force for non-interactive use" unless STDIN.tty?
        warn "Destroy the VM, disk and logs in #{File.expand_path(@instance.dir)}? Type yes to continue."
        return 1 unless STDIN.gets&.strip == "yes"
      end
      with_stopped_vm do
        # Never remove the directory recursively. It may contain user files
        # or even the shared cache when the project is the home directory.
        files = [@instance.disk, @instance.boot_log, @instance.log, @instance.manifest]
        files.select! { |path| File.exist?(path) || File.symlink?(path) }
        files.each do |path|
          stat = File.lstat(path)
          raise "refusing to remove #{path}" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
        end
        if files.include?(@instance.disk)
          disk = File.open(@instance.disk, File::RDONLY | File::NOFOLLOW | File::NONBLOCK)
          raise "disk already in use" unless disk.flock(File::LOCK_EX | File::LOCK_NB)
        end
        File.unlink(@instance.socket) if File.socket?(@instance.socket)
        files.each { |path| File.unlink(path) }
        File.unlink(@instance.lock)
        Dir.rmdir(@instance.dir) if Dir.empty?(@instance.dir)
      ensure
        disk&.close
      end
      puts "destroyed"
      0
    end

    def exec_options(args, sudo:)
      user = sudo ? "root" : nil
      input = false
      while args.first&.start_with?("-")
        flag = args.shift
        case flag
        when "--"
          break
        when "-i"
          input = true
        when "--user", /\A--user=/
          raise ArgumentError, "user already specified" if user
          user = flag == "--user" ? args.shift : flag.delete_prefix("--user=")
          if !user || user.empty? || user.start_with?("-")
            raise ArgumentError, "expected a user name or UID after --user"
          end
        else
          raise ArgumentError, "unknown exec option #{flag}. Use -- before the command"
        end
      end
      raise ArgumentError, "usage: unspin exec [-i] [--user USER] CMD [ARG...]" if args.empty?
      options = {"argv" => args, "user" => user == "root" ? "0" : user.to_s}
      # Read before connecting so a slow producer never blocks the daemon's
      # control socket. kwtty pipes carry a finite, binary input and EOF.
      options["stdin"] = [STDIN.binmode.read].pack("m0") if input
      options
    end

    def client(command, args)
      return stopped(command) unless @instance.directory?
      return stopped(command) unless File.socket?(@instance.socket)
      options = {}
      if command == "exec" || command == "sudo"
        options = exec_options(args, sudo: command == "sudo")
        command = "exec"
      elsif command == "snapshot"
        options["name"] = args.first
      elsif command == "provision"
        options["scripts"] = instance_config(provision: true).fetch("scripts")
      end
      socket = @instance.connect
      return stopped(command) unless socket
      return copy(socket, args) if command == "cp"
      request(socket, command, options)
    ensure
      socket&.close
    end

    # kwtty pipes carry arbitrary bytes. Only the fixed script is parsed by
    # the guest shell, and the destination is always a positional argument.
    UPLOAD = <<~'SH'
      set -eu
      test ! -d "$1" || { echo "expected a file destination" >&2; exit 1; }
      tmp=$(mktemp "$1.unspin-XXXXXXXX")
      trap 'rm -f "$tmp"' EXIT
      cat > "$tmp"
      mv -f "$tmp" "$1"
    SH

    def copy(socket, args)
      unless args.length == 2 && args.count { |s| s.start_with?(":") } == 1 &&
             args.any? { |s| s.start_with?(":/") && s.size > 2 }
        raise ArgumentError, "usage: unspin cp HOST :/guest/path or unspin cp :/guest/path HOST"
      end
      source, dest = args
      if dest.start_with?(":")
        raise ArgumentError, "expected a regular file: #{source}" unless File.file?(source)
        options = {"argv" => ["/bin/sh", "-c", UPLOAD, "cp", dest.delete_prefix(":")],
                   "stdin" => [File.binread(source)].pack("m0")}
        return request(socket, "exec", options)
      end

      # A partial transfer or a guest error must not truncate a host file.
      path = File.expand_path(dest)
      raise ArgumentError, "expected a regular file: #{dest}" if File.exist?(path) && !File.file?(path)
      Tempfile.create(".unspin-cp", File.dirname(path)) do |file|
        file.binmode
        options = {"argv" => ["cat", source.delete_prefix(":")]}
        code = request(socket, "exec", options, output: file)
        file.close
        File.rename(file.path, path) if code.zero?
        code
      end
    end

    def stopped(command)
      puts "stopped"
      %w[status halt].include?(command) ? 0 : 1
    end

    def request(socket, command, options, quiet: false, output: STDOUT)
      socket.puts(JSON.generate(options.merge("command" => command)))
      code = receive(socket, quiet: quiet, output: output)
      return code unless command == "console" && code.zero?
      warn "Connected. Type exit to log out or press Ctrl+] to detach."
      if STDIN.tty?
        detached = STDIN.raw { relay(socket) }
        # A respawned shell may already have printed its prompt on logout.
        if STDOUT.tty?
          STDOUT.write(detached || ENV["TERM"] == "dumb" ? "\n" : "\r\e[2K")
        end
      else
        relay(socket)
      end
      0
    end

    def receive(socket, quiet: false, output: STDOUT)
      log = nil
      loop do
        line = socket.gets
        raise "VM disconnected. See #{@instance.log}" unless line
        response = JSON.parse(line)
        if response.key?("boot")
          unless quiet
            log ||= BootLog.new(STDERR)
            log.write(response.fetch("boot").unpack1("m0"))
          end
          next
        end
        log&.draw
        code = response.fetch("code")
        unless quiet && code.zero?
          output.write(response.fetch("stdout").unpack1("m0"))
          STDERR.write(response.fetch("stderr").unpack1("m0"))
        end
        return code
      end
    end

    def relay(socket)
      STDOUT.sync = true
      loop do
        readers = IO.select([socket, STDIN])[0]
        STDOUT.write(socket.readpartial(16_384)) if readers.include?(socket)
        next unless readers.include?(STDIN)
        data = STDIN.readpartial(4096)
        detach = data.b.index("\x1d")
        socket.write(detach ? data.byteslice(0, detach) : data)
        return true if detach
      end
    rescue EOFError, Errno::EPIPE, Errno::ECONNRESET
      nil
    end
  end
end
