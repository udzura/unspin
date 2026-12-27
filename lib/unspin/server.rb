# frozen_string_literal: true

require_relative "../../vendor/packages/wardite-unkernel-0.4.1/lib/wardite/unkernel"

require_relative "snapshots"
require_relative "ports"
require_relative "agent"
require_relative "host_memory"
require_relative "proc_memory"

module Unspin
  # One daemon owns the serial terminal, the guest, and the vsock endpoints.
  class Server
    def run
      Process.setsid
      File.umask(0o077)
      @config = JSON.parse(STDIN.gets)
      @instance = Instance.new(@config.fetch("instance"))
      raise "missing instance directory" unless @instance.directory?
      @jobs = []
      @agent = Agent.new
      @lock = File.open(@instance.lock, File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK, 0o600)
      raise "invalid project lock" unless @lock.stat.file? && @lock.stat.nlink == 1
      raise "another VM is starting or running" unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
      # Check again under the same lock as up and destroy. An early CLI
      # check alone cannot exclude another creator of the same instance.
      @instance.check_unused! if @config["new_instance"]
      @locked = true
      File.unlink(@instance.socket) if File.socket?(@instance.socket)
      initial = start_guest
      if initial["code"] != 0
        shutdown
        respond(STDOUT, initial)
        return 1
      end
      @server ||= UNIXServer.new(@instance.socket)
      @instance.record(@config)
      initial["stdout"] += status
      respond(STDOUT, initial)
      @started = true
      serve
      0
    rescue StandardError => error
      warn error.full_message
      respond(STDOUT, result(1, "", "#{error.message}\n")) unless @started
      1
    ensure
      begin
        shutdown
      ensure
        @console&.close
        @serial&.close
        @server&.close
        File.unlink(@instance.socket) if @locked && File.socket?(@instance.socket)
        @lock&.close
      end
    end

    private

    def start_guest
      name = @config.fetch("name")
      BootLog.record(@instance.boot_log, name) do |log|
        @boot_log = log
        kernel = VM.prepare { |message| progress("#{message}\n") }
        progress("Loading unkernel.wmir and alpine.erofs\n")
        if (path = @config["restore"])
          progress("Restoring #{File.basename(path)}\n")
          if @config.fetch("persistent")
            Snapshots.with_working_disk(@instance) do |disk|
              boot(kernel, disk, path)
              @server = UNIXServer.new(@instance.socket)
            end
          else
            boot(kernel, nil, path)
          end
          start_agent
          return result
        end
        boot(kernel, @config["persistent"] ? @instance.disk : nil)
        progress("Setting hostname to #{name}\n")
        hostname = @vm.exec("hostname", name, user: "0")
        raise "setting hostname: #{hostname.stderr}" unless hostname.success?
        initial = provision(@config.fetch("scripts"))
        start_agent if initial["code"].zero?
        initial
      end
    ensure
      @boot_log = nil
    end

    def start_agent
      return if @agent.snapshot
      progress("Starting unspin-agent as user\n")
      @agent.warm(@vm)
    rescue StandardError => error
      warn "unspin-agent unavailable, using kwtty: #{error.message}"
    end

    def progress(bytes)
      @boot_log.write(bytes)
      STDOUT.puts(JSON.generate("boot" => [bytes].pack("m0")))
      STDOUT.flush
    end

    def boot(kernel, disk, restore = nil)
      @serial, slave = UNIXSocket.pair
      @pending = "".b
      # Unkernel.boot waits for the first prompt. Drain the serial port as it
      # boots, then hand it to the normal console loop before sending results.
      finished, signal = IO.pipe
      reader = Thread.new do
        loop do
          ready = IO.select([@serial, finished]).first
          break unless ready.include?(@serial)
          progress(read_serial)
        end
      rescue EOFError
        # A boot failure closes the serial port.
      end
      begin
        @config["ports"] = Ports.bind(@config.fetch("forwards")) do |ports|
          @vm = Wardite::Unkernel.boot(
            host_command: VM.host_command(kernel, @instance.name),
            kwemu_jit: @config.fetch("kwemu_jit"),
            wasi: @config.fetch("wasi"), wasi_cache: @config.fetch("wasi_cache"),
            wasi_command: @config["wasi"] ? [VM::BINARY, "--wasi-worker"] : nil,
            idle_gc: @config.fetch("idle_gc"),
            data: disk, restore: restore,
            share: @config["share"], share_target: @config["share_target"],
            net: @config.fetch("network"), forwards: ports,
            kwnet_path: BUNDLED ? VM::KWNET : nil,
            console_io: slave, log: STDERR, timeout: 180
          )
        end
      ensure
        signal.close
        slave.close
        reader.value
        finished.close
      end
      # Workers run the same executable. Identify the VM before provisioners
      # or clients can start a WASI command and keep checking its identity.
      @vm_pid = HostMemory.sample(VM::BINARY)&.fetch(:pid) if @config["wasi"]
      if restore
        state = Wardite::Unkernel::Snapshot.new(restore)
        @pending = state.metadata.fetch("console").unpack1("m0")
        @agent = Agent.new(state.metadata["agent"])
      end
    end

    def shutdown
      vm = @vm
      @vm = nil
      vm.shutdown if vm
    end

    def status
      text = +"running: #{@config.fetch('name')} (#{@config.fetch('image')})\n"
      @config.fetch("ports").each { |host, guest| text << "TCP 127.0.0.1:#{host} -> #{guest}\n" }
      text
    end

    def result(code = 0, out = "", err = "")
      {"code" => code, "stdout" => out, "stderr" => err}
    end

    def respond(socket, response)
      # kwtty output may contain arbitrary bytes, including invalid UTF-8.
      packet = response.merge("stdout" => [response.fetch("stdout")].pack("m0"),
                              "stderr" => [response.fetch("stderr")].pack("m0"))
      socket.puts(JSON.generate(packet))
      socket.flush
    end

    def provision(scripts, vm = @vm)
      out = "".b
      err = "".b
      scripts.each_with_index do |script, index|
        progress("Running provisioner #{index + 1}/#{scripts.size}\n") if @boot_log
        step = vm.exec("/bin/sh", "-eu", "-s", stdin: script.fetch("script"), user: script.fetch("user"))
        out << step.stdout
        err << step.stderr
        unless step.success?
          failure = "Provisioner #{index + 1} failed.\n"
          @boot_log&.write(failure)
          err << failure
          return result(step.exitstatus || 128 + step.termsig, out, err)
        end
      end
      result(0, out, err)
    end

    def serve
      while @vm && @vm.alive?
        streams = [@server, @serial]
        streams << @console if @console
        ready = IO.select(streams, nil, nil, 0.5)
        next unless ready
        ready[0].each do |io|
          if io == @server
            handle(@server.accept)
          elsif io == @serial
            read_serial
          elsif io == @console
            read_console
          end
          break unless @vm
        end
      end
    rescue EOFError
      # The guest powered off on its own console.
    end

    # Alpine init respawns the hvc0 login after logout. Tracking its PID
    # keeps the console attached when a nested shell exits.
    LOGIN_PID = <<~'SH'
      for pid in $(cat /proc/1/task/1/children); do
        if [ "/proc/$pid/fd/0" -ef /dev/hvc0 ]; then
          echo "$pid"
          exit 0
        fi
      done
      exit 1
    SH
    PROMPT_QUERY = "\e[6n"

    def read_serial
      data = @serial.readpartial(16_384)
      previous = @pending.bytesize
      @pending << data
      if @console
        # BusyBox asks for the cursor position at a fresh prompt. Check the
        # PID at that point, including a query split across serial reads.
        query = @pending.index(PROMPT_QUERY, [previous - PROMPT_QUERY.size + 1, 0].max)
        if query && login_ended?
          # Preserve any final command output bundled with the next prompt.
          newline = @pending.rindex("\n", query)
          @console.write(@pending.byteslice(previous..newline)) if newline && newline >= previous
          detach
        else
          @console.write(data)
        end
      end
      data
    rescue Errno::EPIPE, Errno::ECONNRESET
      detach
    ensure
      @pending = @pending.byteslice(-4096, 4096) if @pending.bytesize > 4096
    end

    # An old prompt can signal logout before init has attached the next
    # login to hvc0. Retry only that gap, with one deadline for all probes.
    def console_login
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      loop do
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        break unless remaining.positive?
        login = @vm.exec("/bin/sh", "-c", LOGIN_PID, user: "0", timeout: remaining)
        return "/proc/#{login.stdout.strip}" if login.success?
        break unless login.exitstatus == 1
        sleep 0.05
      end
      raise "console login unavailable"
    end

    def login_ended?
      @vm.exec("test", "-d", @login, timeout: 5).exitstatus == 1
    rescue IOError, Timeout::Error => error
      warn "checking console login: #{error.message}"
      false
    end

    def read_console
      @serial.write(@console.readpartial(4096))
    rescue EOFError, Errno::ECONNRESET
      detach
    end

    def detach
      @console&.close
      @console = @login = nil
    end

    def execute_job(request, vm)
      action = request.fetch("command")
      return provision(request.fetch("scripts"), vm) if action == "provision"
      if action == "memory-inspect"
        # Read the host counters before starting the short-lived guest command.
        report = vm.memory_stats
        report.fetch(:host)[:process] = HostMemory.sample(VM::BINARY, vm_pid: @vm_pid)
        report[:guest] = ProcMemory.guest(vm)
        return result(0, JSON.generate({name: @instance.name}.merge(report)))
      end

      command = if action == "stats" || action == "ports"
        @agent.sample(vm, action)
      else
        argv = request.fetch("argv")
        input = request.fetch("stdin", "").unpack1("m0")
        # Only ordinary CLI exec sets an explicit empty user. Copies omit
        # it, and sudo and --user require kwtty to select the account.
        fast = @agent.exec(vm, argv, input) if request["user"] == ""
        fast || vm.exec(*argv, user: request.fetch("user", ""), stdin: input)
      end
      if action == "ports" && command.success?
        report = Ports.report(@instance.name, @config.fetch("ports"), command.stdout)
        return result(0, JSON.generate(report))
      end
      result(command.exitstatus || 128 + command.termsig, command.stdout, command.stderr)
    end

    # A long kwtty program must not block the control socket or serial
    # terminal. Only the event loop changes VM state and takes snapshots.
    def run_job(socket, message)
      @jobs.reject! { |job| !job.alive? }
      raise "too many active commands" if @jobs.size >= 64
      @jobs << Thread.new(socket, message, @vm) do |client, request, vm|
        begin
          response = execute_job(request, vm)
        rescue StandardError => error
          response = result(1, "", "#{error.message}\n")
        end
        respond(client, response)
      rescue Errno::EPIPE, Errno::ECONNRESET
        # The caller disconnected while its command was in progress.
      ensure
        client.close
      end
    end

    def handle(socket)
      line = socket.gets
      return unless line
      message = JSON.parse(line)
      case message.fetch("command")
      when "status"
        respond(socket, result(0, status))
      when "exec", "provision", "stats", "ports", "memory-inspect"
        run_job(socket, message)
        socket = nil
      when "snapshot"
        name = message.fetch("name")
        path = Snapshots.path(name, create: true)
        metadata = Snapshots.metadata(@config, @pending)
        metadata["agent"] = @agent.snapshot
        @vm.snapshot(path, metadata: metadata)
        respond(socket, result(0, "saved #{name}\n"))
      when "console"
        raise "console already attached" if @console
        @login = console_login
        respond(socket, result)
        socket.write(@pending.split("\n").last.to_s.delete_suffix(PROMPT_QUERY))
        @console = socket
      when "halt"
        shutdown
        respond(socket, result(0, "stopped\n"))
      else
        raise "unknown control request"
      end
    rescue Errno::EPIPE, Errno::ECONNRESET
      # A disconnected client does not own the guest.
    rescue StandardError => error
      respond(socket, result(1, "", "#{error.message}\n"))
    ensure
      socket&.close unless socket == @console
    end
  end
end
