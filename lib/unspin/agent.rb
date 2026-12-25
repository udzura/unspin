# frozen_string_literal: true

module Unspin
  # Keep one private guest executable per VM, shared by concurrent clients.
  # No guest work or host file reads are needed until the first sample.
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

    def initialize
      @lock = Mutex.new
    end

    def sample(vm, command)
      path = @lock.synchronize { @path ||= install(vm) }
      result = vm.exec(path, command, user: "user")
      # Recover on the next request if the guest has cleaned /tmp.
      @lock.synchronize { @path = nil if @path == path } unless result.success?
      result
    end

    private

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
