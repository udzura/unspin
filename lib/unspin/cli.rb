# frozen_string_literal: true

require_relative "boot_log"
require_relative "vm"

module Unspin
  STATE = ".unspin"
  SOCKET = ".unspin/control.sock"
  LOG = ".unspin/host.log"
  LOCK = ".unspin/lock"
  DISK = ".unspin/data.ext4"
  BOOT_LOG = ".unspin/boot.log"
  VERSION = "0.1.0"

  class CLI
    HELP = <<~TEXT
      Usage: unspin COMMAND
        init            Write a sample Unfile in the current directory
        validate        Evaluate the trusted Unfile and check the configuration
        prepare         Fetch Alpine and prepare its kernel without starting a VM
        up [--quiet]    Boot and provision Alpine (--quiet silences successful runs)
        restart [--quiet]   Reload the Unfile and reboot, preserving the disk
        snapshot NAME   Save the running VM and keep it running
        snapshots       List this project's saved states
        snapshot --delete NAME   Permanently remove a saved state
        restore NAME    Replace the VM and its disk with the saved state
        fork NAME DIR [--forward HOST:GUEST]    Start a copy in a new directory
        destroy [--force]   Stop the VM and delete this project's disk and logs
        logs [--host]   Print the last boot log or the host diagnostics
        doctor          Check the installation and cached images offline
        status          Show the state of this directory's VM
        console         Enter the guest shell (exit logs out, Ctrl+] detaches)
        cp SRC DST      Copy one file (prefix the guest path with :/)
        exec [-i] [--user USER] [--] CMD ...    Run a guest command over vsock
        sudo [-i] [--] CMD ...                 Run as guest root
                          -i forwards stdin through EOF
        provision       Run this Unfile's provisioners again
        halt, stop      Sync the guest and power it down
    TEXT

    def run(args)
      command = args.shift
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
        config = Unspin.read_config
        puts "Valid Unfile (#{config['image']}, #{config['scripts'].size} provisioners)"
      when "doctor"
        require_relative "doctor"
        return Doctor.new.run
      when "logs"
        return logs(host_log ? LOG : BOOT_LOG)
      when "prepare"
        path = VM.prepare { |message| warn message }
        puts "Ready to boot with #{path}"
      when "__serve"
        require_relative "server"
        return Server.new.run
      when "up", "restart"
        return start(quiet, restart: command == "restart")
      when "destroy"
        return destroy(force)
      when "status", "console", "exec", "sudo", "cp", "provision", "halt", "stop"
        command = "halt" if command == "stop"
        return client(command, args)
      else
        raise ArgumentError, "unknown command #{command}. See unspin --help"
      end
      0
    end

    private

    def connect
      raise "invalid control socket" if File.symlink?(SOCKET)
      UNIXSocket.new(SOCKET)
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      nil
    end

    def state_directory
      begin
        Dir.mkdir(STATE, 0o700)
      rescue Errno::EEXIST
        # Check an existing directory before opening files in it.
      end
      stat = File.lstat(STATE)
      unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o077).zero?
        raise "expected a private .unspin directory owned by the current user (mode 0700)"
      end
    end

    def logs(path)
      raise "no log at #{path}. Run unspin up first" unless File.exist?(STATE)
      state_directory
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

    def snapshot_command(command, args)
      if command == "snapshots" && args.empty?
        return 0 unless File.exist?(STATE)
        state_directory
        puts Snapshots.list
        return 0
      end
      if command == "snapshot" && args.size == 2 && args.first == "--delete"
        state_directory
        Snapshots.delete(args.last)
        puts "deleted #{args.last}"
        return 0
      end
      return fork_snapshot(args) if command == "fork"
      unless %w[snapshot restore].include?(command) && args.size == 1
        raise ArgumentError, "unexpected arguments. See unspin --help"
      end
      name = Snapshots.validate(args.first)
      return client(command, args) if command == "snapshot"

      state_directory
      config = Unspin.read_config
      path = Snapshots.verify(name, config)
      start(false, restart: true, config: config, restore: path)
    end

    def fork_snapshot(args)
      require_relative "fork"
      name, dir = args.shift(2)
      raise ArgumentError, "usage: unspin fork NAME DIR [--forward HOST:GUEST]" unless dir && !dir.empty?
      state_directory
      source = Unspin.read_config
      path = Snapshots.verify(name, source)
      project = Fork.new(source, args)
      VM.check_build
      VM.check_network if source.fetch("network")
      project.create(dir)
      Dir.chdir(dir) do
        code = start(false, config: project.settings, restore: path)
        if code.zero?
          puts "forked #{name} into #{dir}"
        else
          warn "fork failed. See #{File.join(dir, LOG)}"
        end
        return code
      end
    end

    def start(quiet, restart: false, config: Unspin.read_config, restore: nil)
      state_directory
      if !restart && (socket = connect)
        return request(socket, "status", {}, quiet: quiet)
      end
      VM.check_build
      VM.check_network if config.fetch("network")
      with_stopped_vm {} if restart
      local, remote = UNIXSocket.pair
      log = File.open(LOG, File::WRONLY | File::CREAT | File::APPEND | File::NOFOLLOW, 0o600)
      pid = Process.spawn(VM.environment, COMMAND, "__serve", in: remote, out: remote, err: log)
      remote.close
      log.close
      warn BootLog.heading(config.fetch("name")) unless quiet
      local.puts(JSON.generate(config.merge("restore" => restore)))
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
      socket = connect
      if socket
        code = request(socket, "halt", {}, quiet: true)
        raise "failed to halt the VM" unless code.zero?
      end
      flags = File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open(LOCK, flags, 0o600) do |lock|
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

    def destroy(force)
      return 0 unless File.exist?(STATE) || File.symlink?(STATE)
      state_directory
      unless force
        raise "destroy needs confirmation. Pass --force for non-interactive use" unless STDIN.tty?
        warn "Destroy the VM, disk and logs in #{File.expand_path(STATE)}? Type yes to continue."
        return 1 unless STDIN.gets&.strip == "yes"
      end
      with_stopped_vm do
        # Never remove the directory recursively. It may contain user files
        # or even the shared cache when the project is the home directory.
        files = [DISK, BOOT_LOG, LOG].select { |path| File.exist?(path) || File.symlink?(path) }
        files.each do |path|
          stat = File.lstat(path)
          raise "refusing to remove #{path}" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
        end
        if files.include?(DISK)
          disk = File.open(DISK, File::RDONLY | File::NOFOLLOW | File::NONBLOCK)
          raise "disk already in use" unless disk.flock(File::LOCK_EX | File::LOCK_NB)
        end
        File.unlink(SOCKET) if File.socket?(SOCKET)
        files.each { |path| File.unlink(path) }
        File.unlink(LOCK)
        Dir.rmdir(STATE) if Dir.empty?(STATE)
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
      return stopped(command) unless File.exist?(STATE)
      state_directory
      return stopped(command) unless File.socket?(SOCKET)
      options = {}
      if command == "exec" || command == "sudo"
        options = exec_options(args, sudo: command == "sudo")
        command = "exec"
      elsif command == "snapshot"
        options["name"] = args.first
      elsif command == "provision"
        options["scripts"] = Unspin.read_config.fetch("scripts")
      end
      socket = connect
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
        raise "VM disconnected. See #{LOG}" unless line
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
