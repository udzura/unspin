# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "tmpdir"

def prepare(cli, env = {}, success: true)
  out, err, status = Open3.capture3(env, cli, "prepare")
  raise "prepare #{status}: #{out}#{err}" unless status.success? == success
  [out.delete_prefix("Ready to boot with ").strip, err]
end

Dir.mktmpdir("unspin-prepare") do |dir|
  root = File.join(dir, "shared installation")
  home = File.join(dir, "private home")
  FileUtils.mkdir_p(root)
  FileUtils.cp_r(%w[exe lib].map { |name| File.expand_path("../#{name}", __dir__) }, root)
  cli = File.join(root, "exe/unspin")
  binary = File.join(root, "build/bin/unspin-vm")
  FileUtils.mkdir_p(File.dirname(binary))
  ENV["UNSPIN_HOME"] = home
  ENV["PATH"] = "#{dir}:#{ENV.fetch('PATH')}"
  # Local fixtures preserve the real fetch, lock and verification paths.
  images = File.join(root, "lib/unspin/images.rb")
  source = File.read(images)
  %w[unkernel.wasm alpine.erofs].each do |name|
    source.sub!(/"#{Regexp.escape(name)}" => "[0-9a-f]{64}"/, %("#{name}" => "#{Digest::SHA256.hexdigest(name)}"))
  end
  File.write(images, source)
  File.write("#{dir}/curl", <<~'SH')
    #!/bin/sh
    set -eu
    while [ "$1" != "-o" ]; do shift; done
    name=${3##*/}
    echo "$name" >> "$UNSPIN_HOME/fetches"
    if [ -n "${OFFLINE:-}" ]; then exit 1; fi
    printf %s "${CORRUPT:-}$name" > "$2"
  SH
  File.chmod(0o755, "#{dir}/curl")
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

  Dir.chdir(dir) do
    hint = prepare(cli, {}, success: false).last.strip
    raise "missing setup hint" unless hint.end_with?("Run ./script/setup in #{File.realpath(root)}")
    File.chmod(0o755, binary)
    paths = 2.times.map { Thread.new { prepare(cli).first } }.map(&:value)
    wmir = paths.first
    raise "duplicate compilation or wrong default" unless paths.uniq.size == 1 && File.read("#{wmir}.calls") == "65536\n"
    raise "unexpected state" if File.exist?(".unspin") || File.exist?("#{root}/build/images")
    raise "duplicate downloads" unless File.readlines("#{home}/fetches").size == 2
    raise "offline reuse" unless prepare(cli, {"OFFLINE" => "1"}).last.empty?
    alpine = Dir["#{home}/images/*/alpine.erofs"].fetch(0)
    File.write(alpine, "bad")
    raise "network failure ignored" unless prepare(cli, {"OFFLINE" => "1"}, success: false).last.include?("failed to fetch")
    raise "corrupt download" unless prepare(cli, {"CORRUPT" => "x"}, success: false).last.include?("SHA-256 mismatch")
    raise "published unverified bytes" unless File.read(alpine) == "bad"
    prepare(cli)
    raise "repair failed" unless File.read(alpine) == "alpine.erofs"
    File.open(binary, "a") { |file| file.puts "# new VM" }
    prepare(cli, {"FAIL_PREPARE" => "1"}, success: false)
    raise "lost previous image" unless File.read(wmir) == "unkernel.wasm"
    fresh = prepare(cli, {"SPINEL_GC_HEADROOM_KB" => "4096"}).first
    raise "stale VM" if fresh == wmir
    raise "ignored user override" unless File.readlines("#{fresh}.calls").last == "4096\n"
    File.write(fresh, "stale")
    prepare(cli)
    raise "unrepaired kernel" unless File.read(fresh) == "unkernel.wasm"
    File.link("#{fresh}.sha256", "other-file")
    raise "unsafe stamp" unless prepare(cli, {}, success: false).last.include?("invalid kernel stamp")
  end
end
puts "Verified downloads, concurrent preparation, cache repair and invalidation OK"
