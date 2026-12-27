# frozen_string_literal: true

require_relative "agent/request"

module Unspin
  # Keep one private guest executable per VM, shared by concurrent clients.
  # Bootstrap only after provisioning, so the agent inherits the final user.
  class Agent
    BINARY = File.join(ROOT, BUNDLED ? "guest" : "build/guest", "unspin-agent")
    UPLOAD = <<~'SH'
      set -eu
      file=$(mktemp /tmp/unspin-agent.XXXXXXXX)
      trap 'rm -f "$file"' EXIT
      cat > "$file"
      printf '%s\n' "$file"
      cat "$file"
      trap - EXIT
    SH

    def initialize(endpoint = nil)
      @lock = Mutex.new
      @endpoint = endpoint
    end

    # A restored guest already has the listener. Never execute an old /tmp
    # path from a snapshot. A stale endpoint gets a fresh verified upload.
    def snapshot
      @lock.synchronize { @endpoint }
    end

    def warm(vm)
      @lock.synchronize { @endpoint ||= start(vm) }
    end

    def exec(vm, argv, stdin)
      # Keep the established kwtty path for bulk input, oversized requests
      # and guests without a resident agent. No shell parses the arguments.
      return if argv.empty? || argv.first.empty? || stdin.bytesize > 4096
      return unless snapshot&.fetch("exec", false)
      raise ArgumentError, "invalid command argument" if argv.any? { |arg| arg.include?("\0") }
      args = argv.join("\0").b << "\0"
      return if args.bytesize > 65_535
      request(vm, "E".b << [args.bytesize, stdin.bytesize].pack("V2") << args << stdin, fallback: true)
    end

    def sample(vm, command)
      request(vm, {"stats" => "S", "ports" => "P"}.fetch(command))
    end

    private

    def request(vm, payload, fallback: false)
      2.times do
        begin
          endpoint = warm(vm)
        rescue StandardError
          # Only bootstrap errors are safe to redirect to kwtty.
          return if fallback
          raise
        end
        response = Request.new(endpoint.fetch("cookie"), payload).call(vm, endpoint.fetch("port"))
        return response if response
        @lock.synchronize { @endpoint = nil if @endpoint.equal?(endpoint) }
      end
      raise IOError, "guest agent unavailable" unless fallback
      nil
    end

    def start(vm)
      path = install(vm)
      cookie = Random.urandom(16).unpack1("H*")
      result = vm.exec(path, "serve", user: "user", stdin: cookie)
      raise "cannot start unspin-agent: #{result.stderr.strip}" unless result.success?
      port = Integer(result.stdout, 10)
      raise "invalid agent port" unless port.between?(1024, 0xffff_fffe)
      {"port" => port, "cookie" => cookie, "exec" => true}
    ensure
      # The running image stays mapped. Do not leave stale executables in
      # /tmp or trust a guest pathname on the next bootstrap.
      vm.exec("rm", "-f", path, user: "user") if path
    end

    def install(vm)
      unless File.file?(BINARY)
        raise "missing unspin-agent. Reinstall unspin" if BUNDLED
        raise "missing unspin-agent. Run ./script/setup in #{ROOT}"
      end
      bytes = File.binread(BINARY)
      result = vm.exec("/bin/sh", "-c", UPLOAD, stdin: bytes, user: "user")
      raise "cannot upload unspin-agent: #{result.stderr.strip}" unless result.success?

      # Only the first line is text. The rest is the file read back from the guest.
      path, newline, copy = result.stdout.partition("\n")
      unless newline == "\n" && %r{\A/tmp/unspin-agent\.[a-zA-Z0-9]{8}\z}.match?(path)
        raise "invalid agent path"
      end

      begin
        raise "unspin-agent readback mismatch" unless copy == bytes
        mode = vm.exec("chmod", "700", path, user: "user")
        raise "cannot enable unspin-agent: #{mode.stderr.strip}" unless mode.success?
      rescue StandardError
        vm.exec("rm", "-f", path, user: "user")
        raise
      end
      path
    end
  end
end
