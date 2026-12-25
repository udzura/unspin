# frozen_string_literal: true

require "digest"

module Unspin
  # Keep one private guest executable per VM, shared by concurrent clients.
  # No guest work or host file reads are needed until the first sample.
  class Agent
    BINARY = File.join(ROOT, BUNDLED ? "guest" : "build/guest", "unspin-agent")
    INSTALL = <<~'SH'
      set -eu
      file=$(mktemp /tmp/unspin-agent.XXXXXXXX)
      trap 'rm -f "$file"' EXIT
      cat > "$file"
      printf '%s  %s\n' "$1" "$file" | sha256sum -c - >/dev/null
      chmod 700 "$file"
      printf '%s\n' "$file"
      trap - EXIT
    SH

    def initialize
      @lock = Mutex.new
    end

    def sample(vm)
      path = @lock.synchronize { @path ||= install(vm) }
      result = vm.exec(path, "stats", user: "user")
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
      result = vm.exec("/bin/sh", "-c", INSTALL, "install-agent", Digest::SHA256.hexdigest(bytes),
                       stdin: bytes, user: "user")
      raise "cannot install unspin-agent: #{result.stderr.strip}" unless result.success?
      path = result.stdout.strip
      raise "invalid agent path" unless %r{\A/tmp/unspin-agent\.[a-zA-Z0-9]{8}\z}.match?(path)
      path
    end
  end
end
