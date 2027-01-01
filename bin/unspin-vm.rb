# frozen_string_literal: true

require "wardite-unkernel"
require "lib/wardite/unkernel/wasi_program"
require "lib/wardite/unkernel/smp_host"

if ARGV[0] == "--version"
  puts "wardite-unkernel #{Wardite::Unkernel::VERSION} / Wardite #{Wardite::VERSION}"
  exit 0
end

# A separate process per WASI command, with private protocol pipes on stdin/stdout.
if ARGV[0] == "--wasi-worker"
  Wardite::Unkernel::WasiProgram.new.run
  exit 0
end

# Compile with the same Wardite runtime and optimization defaults as the guest.
if ARGV[0] == "--compile-wmir"
  abort "usage: unspin-vm --compile-wmir INPUT.wasm OUTPUT.wmir" unless ARGV.size == 3
  File.open(ARGV.fetch(1), "rb") do |file|
    Wardite::BinaryLoader.load_from_buffer(file, emit_wmir: ARGV.fetch(2))
  end
  exit 0
end

smp = ARGV.first == "--smp"
if smp
  ARGV.shift
  # The Fluxpinel CLI sets SPINEL_WORKERS=1 for its own interpreter.
  # Give each CPU an OS worker before Spinel starts the first thread.
  ENV["SPINEL_WORKERS"] = Wardite::Unkernel::SmpHost::CPUS.to_s
end

if RUBY_PLATFORM.include?("darwin")
  module ActivityMonitor
    ffi_cflags "-Wl,-framework,CoreFoundation"
    ffi_func :unspin_set_display_name, [:str], :void
  end

  if ENV["WARDITE_UNKERNEL_EXEC"] == "1" && ARGV.size == 3 && ARGV[0].start_with?("[")
    ActivityMonitor.unspin_set_display_name("unspin-vm #{ARGV.shift}")
  end
end

abort "start the VM with unspin up" unless ARGV.size == 2 && ENV["WARDITE_UNKERNEL_EXEC"] == "1"

host = if smp
  Wardite::Unkernel::SmpHost.new(
    alpine_path: ARGV.fetch(1), console: true, commands: true,
    idle_gc: ENV["WARDITE_UNKERNEL_IDLE_GC"] == "1",
    devices: ENV["WARDITE_UNKERNEL_DEVICES"].to_s, verbose: true
  )
else
  Wardite::Unkernel::Host.new(
    alpine_path: ARGV.fetch(1), console: true, commands: true,
    kwemu_jit: ENV["WARDITE_KWEMU_JIT"] == "1",
    idle_gc: ENV["WARDITE_UNKERNEL_IDLE_GC"] == "1",
    devices: ENV["WARDITE_UNKERNEL_DEVICES"].to_s, verbose: true
  )
end
exit host.boot(ARGV.fetch(0))
