# frozen_string_literal: true

require_relative "boot_log"
require_relative "vm"

module Unspin
  STATE = ".unspin"
  SOCKET = ".unspin/control.sock"
  LOG = ".unspin/host.log"
  VERSION = "0.1.0"

  class CLI
    HELP = <<~TEXT
      Usage: unspin COMMAND
        init            Write a sample Unfile in the current directory
        validate        Evaluate the trusted Unfile and check the configuration
        prepare         Fetch Alpine and prepare its kernel without starting a VM
        up [--quiet]    Boot and provision Alpine (--quiet silences successful runs)
        status          Show the state of this directory's VM
        console         Enter the guest shell (exit logs out, Ctrl+] detaches)
        cp SRC DST      Copy one file (prefix the guest path with :/)
        exec CMD ...    Run an argument vector in the guest over vsock
        provision       Run this Unfile's provisioners again
        halt, stop      Sync the guest and power it down
    TEXT

    def run(args)
      command = args.shift
      quiet = command == "up" && args.first == "--quiet"
      args.shift if quiet
      if !%w[exec cp].include?(command) && !args.empty?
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
      when "prepare"
        path = VM.prepare { |message| warn message }
        puts "Ready to boot with #{path}"
      when "__serve"
        require_relative "server"
        return Server.new.run
      when "up"
        return start(quiet)
      when "status", "console", "exec", "cp", "provision", "halt", "stop"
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

    def start(quiet)
      config = Unspin.read_config
      state_directory
      if (socket = connect)
        return request(socket, "status", {}, quiet: quiet)
      end
      VM.check_build
      VM.check_network if config.fetch("network")
      local, remote = UNIXSocket.pair
      log = File.open(LOG, File::WRONLY | File::CREAT | File::APPEND | File::NOFOLLOW, 0o600)
      pid = Process.spawn(VM.environment, File.join(ROOT, "unspin"), "__serve", in: remote, out: remote, err: log)
      remote.close
      log.close
      warn BootLog.heading(config.fetch("name")) unless quiet
      local.puts(JSON.generate(config))
      result = receive(local, quiet: quiet)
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
      return copy(socket, args) if command == "cp"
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
