# frozen_string_literal: true

require_relative "../../vendor/packages/wardite-unkernel-0.2.0/lib/wardite/unkernel"

module Unspin
  # One daemon owns the serial terminal, the guest, and the vsock endpoints.
  class Server
    def run
      Process.setsid
      File.umask(0o077)
      ENV["SPINEL_WORKERS"] ||= "2"
      ENV["WARDITE_MIR_WORKERS"] ||= "1"
      @config = JSON.parse(STDIN.gets)
      @lock = File.open(File.join(STATE, "lock"), File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
      raise "another VM is starting or running" unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
      @locked = true
      File.unlink(SOCKET) if File.socket?(SOCKET)
      @serial, slave = UNIXSocket.pair
      @pending = "".b
      begin
        @vm = Wardite::Unkernel.boot(
          host_command: %w[bin/unspin-vm images/unkernel.wasm images/alpine.erofs].map { |path| File.join(ROOT, "build", path) },
          data: @config["persistent"] ? File.join(STATE, "data.ext4") : nil,
          console_io: slave, log: STDERR, timeout: 180
        )
      ensure
        slave.close
      end
      hostname = @vm.exec("hostname", @config.fetch("name"), user: "0")
      raise "setting hostname: #{hostname.stderr}" unless hostname.success?
      initial = provision(@config.fetch("scripts"))
      if initial["code"] != 0
        shutdown
        respond(STDOUT, initial)
        return 1
      end
      @server = UNIXServer.new(SOCKET)
      initial["stdout"] << status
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
        File.unlink(SOCKET) if @locked && File.socket?(SOCKET)
        @lock&.close
      end
    end

    private

    def shutdown
      vm = @vm
      @vm = nil
      vm.shutdown if vm
    end

    def status
      "running: #{@config.fetch('name')} (#{@config.fetch('image')})\n"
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

    def provision(scripts)
      out = "".b
      err = "".b
      scripts.each_with_index do |script, index|
        step = @vm.exec("/bin/sh", "-eu", "-s", stdin: script.fetch("script"), user: script.fetch("user"))
        out << step.stdout
        err << step.stderr
        unless step.success?
          err << "Provisioner #{index + 1} failed.\n"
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

    def read_serial
      data = @serial.readpartial(16_384)
      @pending << data
      @pending = @pending.byteslice(-4096, 4096) if @pending.bytesize > 4096
      @console.write(data) if @console
    rescue Errno::EPIPE, Errno::ECONNRESET
      detach
    end

    def read_console
      @serial.write(@console.readpartial(4096))
    rescue EOFError, Errno::ECONNRESET
      detach
    end

    def detach
      @console&.close
      @console = nil
    end

    def handle(socket)
      line = socket.gets
      return unless line
      message = JSON.parse(line)
      case message.fetch("command")
      when "status"
        respond(socket, result(0, status))
      when "exec"
        command = @vm.exec(*message.fetch("argv"))
        respond(socket, result(command.exitstatus || 128 + command.termsig, command.stdout, command.stderr))
      when "provision"
        respond(socket, provision(message.fetch("scripts")))
      when "console"
        raise "console already attached" if @console
        respond(socket, result)
        socket.write(@pending.split("\n").last.to_s.delete_suffix("\e[6n"))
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
      socket.close unless socket == @console
    end
  end
end
