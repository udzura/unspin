# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# Exercise the real Fluxpinel CLI with a tiny compiler and isolated build tree.
def prepare(cli, env = {}, success: true)
  out, err, status = Open3.capture3(env, cli, "prepare")
  raise "prepare #{status}: #{out}#{err}" unless status.success? == success
  err
end

Dir.mktmpdir("unspin-prepare") do |dir|
  root = File.join(dir, "shared installation")
  FileUtils.mkdir_p(root)
  FileUtils.cp_r(%w[unspin lib].map { |name| File.expand_path("../#{name}", __dir__) }, root)
  cli = File.join(root, "unspin")
  binary = File.join(root, "build/bin/unspin-vm")
  wasm = File.join(root, "build/images/unkernel.wasm")
  wmir = File.join(root, "build/images/unkernel.wmir")
  FileUtils.mkdir_p([File.dirname(binary), File.dirname(wasm)])
  File.write(binary, <<~'SH')
    #!/bin/sh
    set -eu
    test "$1" = --compile-wmir
    echo "$SPINEL_GC_HEADROOM_KB" >> "$3.calls"
    if [ -n "${FAIL_PREPARE:-}" ]; then exit 7; fi
    sleep 0.1
    cp "$2" "$3.new"
    mv "$3.new" "$3"
  SH
  File.chmod(0o755, binary)

  Dir.chdir(dir) do
    raise "missing setup hint" unless prepare(cli, {}, success: false).include?("./setup")
    File.write(wasm, "first")
    # No Unfile, VM state or project-local cache should be needed.
    2.times.map { Thread.new { prepare(cli, {"SPINEL_GC_HEADROOM_KB" => nil}) } }.each(&:value)
    raise "duplicate compilation or wrong default" unless File.read("#{wmir}.calls") == "65536\n"
    raise "unexpected state" if File.exist?(".unspin")
    File.write(wasm, "other")
    prepare(cli, {"FAIL_PREPARE" => "1"}, success: false)
    raise "lost previous image" unless File.read(wmir) == "first"
    prepare(cli, {"SPINEL_GC_HEADROOM_KB" => "4096"})
    raise "stale image" unless File.read(wmir) == "other"
    raise "lost user override" unless File.readlines("#{wmir}.calls").last == "4096\n"
    File.open(binary, "a") { |file| file.puts "# new VM" }
    raise "ignored new VM" unless prepare(cli).include?("Preparing")
    File.write(wmir, "stale")
    prepare(cli)
    raise "ignored corruption" unless File.read(wmir) == "other"
    raise "unexpected recompilation" unless prepare(cli).empty?
    File.link("#{wmir}.sha256", "other-file")
    raise "unsafe stamp" unless prepare(cli, {}, success: false).include?("invalid kernel stamp")
  end
end
puts "Kernel preparation, sharing and invalidation OK"
