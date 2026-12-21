# frozen_string_literal: true

require "wardite-unkernel"

if ARGV[0] == "--version"
  puts "wardite-unkernel #{Wardite::Unkernel::VERSION} / Wardite #{Wardite::VERSION}"
  exit 0
end
abort "start the VM with unspin up" unless ARGV.size == 2 && ENV["WARDITE_UNKERNEL_EXEC"] == "1"

host = Wardite::Unkernel::Host.new(
  alpine_path: ARGV.fetch(1), console: true, commands: true,
  devices: ENV["WARDITE_UNKERNEL_DEVICES"].to_s, verbose: true
)
exit host.boot(ARGV.fetch(0))
