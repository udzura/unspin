# frozen_string_literal: true

module Unspin
  ROOT = File.expand_path("../..", __dir__)
  STATE = ".unspin"
  SOCKET = ".unspin/control.sock"
  LOG = ".unspin/host.log"
  VERSION = "0.1.0"

  class CLI
    HELP = <<~TEXT
      Usage: unspin COMMAND
        init            Write a sample Unfile in the current directory
        validate        Evaluate the trusted Unfile and check the configuration
        up              Start Alpine and run provisioners over vsock
        status          Show the state of this directory's VM
        console         Attach to the guest terminal (Ctrl+] detaches)
        exec CMD ...    Run an argument vector in the guest over vsock
        provision       Run this Unfile's provisioners again
        halt, stop      Sync the guest and power it down
    TEXT

    def run(args)
      command = args.shift
      if command != "exec" && !args.empty?
        raise ArgumentError, "unexpected arguments. See unspin --help"
      end
      case command
      when nil, "help", "-h", "--help"
        puts HELP
      when "version", "--version", "-v"
        puts "unspin #{VERSION}"
      when "init"
        File.open("Unfile", File::WRONLY | File::CREAT | File::EXCL, 0o644) do |file|
          file.write(File.read(File.join(ROOT, "examples/alpine/Unfile")))
        end
        puts "Created Unfile. Review it, then run unspin up."
      when "validate"
        config = Unspin.read_config
        puts "Valid Unfile (#{config['image']}, #{config['scripts'].size} provisioners)"
      when "__serve"
        require_relative "server"
        return Server.new.run
      when "up"
        return start
      when "status", "console", "exec", "provision", "halt", "stop"
        command = "halt" if command == "stop"
        return client(command, args)
      else
        raise ArgumentError, "unknown command #{command}. See unspin --help"
      end
      0
    end

    private

    def connect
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

    def start
      config = Unspin.read_config
      state_directory
      if (socket = connect)
        return request(socket, "status", {})
      end
      unless File.executable?(File.join(ROOT, "build/bin/unspin-vm"))
        raise "the VM is not built. Run ./setup in #{ROOT}"
      end
      local, remote = UNIXSocket.pair
      log = File.open(LOG, File::WRONLY | File::CREAT | File::APPEND | File::NOFOLLOW, 0o600)
      pid = Process.spawn(File.join(ROOT, "unspin"), "__serve", in: remote, out: remote, err: log)
      remote.close
      log.close
      warn "Starting #{config['name']} (Alpine)..."
      local.puts(JSON.generate(config))
      result = receive(local)
      Process.wait(pid) unless result.zero?
      result
    ensure
      socket&.close
      local&.close
      remote&.close
      log&.close
    end

    def client(command, args)
      return stopped(command) unless File.exist?(STATE)
      state_directory
      socket = connect
      return stopped(command) unless socket
      options = {}
      if command == "provision"
        options["scripts"] = Unspin.read_config.fetch("scripts")
      elsif command == "exec"
        args.shift if args[0] == "--"
        raise ArgumentError, "usage: unspin exec CMD [ARG...]" if args.empty?
        options["argv"] = args
      end
      request(socket, command, options)
    ensure
      socket&.close
    end

    def stopped(command)
      puts "stopped"
      %w[status halt].include?(command) ? 0 : 1
    end

    def request(socket, command, options)
      socket.puts(JSON.generate(options.merge("command" => command)))
      code = receive(socket)
      return code unless command == "console" && code.zero?
      warn "Connected. Press Ctrl+] to detach without shutting down."
      if STDIN.tty?
        STDIN.raw { relay(socket) }
      else
        relay(socket)
      end
      0
    end

    def receive(socket)
      line = socket.gets
      raise "VM disconnected. See #{LOG}" unless line
      response = JSON.parse(line)
      STDOUT.write(response.fetch("stdout").unpack1("m0"))
      STDERR.write(response.fetch("stderr").unpack1("m0"))
      response.fetch("code")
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
        break if detach
      end
    rescue EOFError, Errno::EPIPE, Errno::ECONNRESET
      nil
    end
  end
end
