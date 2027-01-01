# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../lib/unspin/initrd"

def prepare(cli, env = {}, success: true, kernel: nil)
  flags = kernel ? ["--kernel", kernel] : []
  out, err, status = Open3.capture3(env, cli, "prepare", *flags)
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
  ENV.delete("SPINEL_GC_HEADROOM_KB")
  ENV.delete("SPINEL_GC_FULL_INTERVAL")
  ENV.delete("UNSPIN_EBPF_KERNEL")
  ENV["PATH"] = "#{dir}:#{ENV.fetch('PATH')}"
  # Local fixtures preserve the real fetch, lock and verification paths.
  images = File.join(root, "lib/unspin/images.rb")
  source = File.read(images)
  layer = File.join(root, "build/guest/capath.cpio")
  FileUtils.mkdir_p(File.dirname(layer))
  archive = "070701".b.ljust(104, "\0")
  File.binwrite(layer, archive)
  distro = File.join(root, "build/guest/distro.cpio")
  extra = "070701distro".b
  File.binwrite(distro, extra)
  source.sub!(/DISTRO_SHA256 = "[0-9a-f]{64}"/, %(DISTRO_SHA256 = "#{Digest::SHA256.hexdigest(extra)}"))
  # Cross the 127-byte section size boundary when appending a newc archive.
  header = "\0asm\1\0\0\0\0\2\1x\0".b
  initrd = "\x0funkernel.initrd070701\0\0".b
  tail = "\0\2\1y".b
  kernel = header + "\x18".b + initrd + tail
  compiled = header + "\x80\x01".b + initrd + archive + tail
  [kernel.sub("initrd", "absent"), kernel.sub("070701", "broken"), header + "\xff".b,
   header + "\x28".b + initrd].each do |invalid|
    begin
      Unspin::Initrd.append(invalid, archive)
    rescue RuntimeError
      next
    end
    raise "accepted an incompatible initramfs"
  end
  source.sub!(/CAPATH_SHA256 = "[0-9a-f]{64}"/, %(CAPATH_SHA256 = "#{Digest::SHA256.hexdigest(archive)}"))
  {"unkernel.wasm" => kernel, "alpine.erofs" => "alpine.erofs",
   "unkernel-smp.wasm" => kernel + "smp", "unkernel-ebpf.wasm" => kernel + "ebpf"}.each do |name, data|
    File.binwrite(File.join(dir, name), data)
    source.sub!(/"#{Regexp.escape(name)}" => "[0-9a-f]{64}"/, %("#{name}" => "#{Digest::SHA256.hexdigest(data)}"))
  end
  File.write(images, source)
  File.write("#{dir}/curl", <<~'SH')
    #!/bin/sh
    set -eu
    while [ "$1" != "-o" ]; do shift; done
    name=${3##*/}
    echo "$name" >> "$UNSPIN_HOME/fetches"
    if [ -n "${OFFLINE:-}" ]; then exit 1; fi
    printf %s "${CORRUPT:-}" > "$2"
    cat "$(dirname "$0")/$name" >> "$2"
  SH
  File.chmod(0o755, "#{dir}/curl")
  File.write(binary, <<~'SH')
    #!/bin/sh
    set -eu
    test "$1" = --compile-wmir
    echo "$SPINEL_GC_HEADROOM_KB $SPINEL_GC_FULL_INTERVAL" >> "$3.calls"
    if [ -n "${FAIL_PREPARE:-}" ]; then exit 7; fi
    sleep 0.1
    cp "$2" "$3.new"
    mv "$3.new" "$3"
  SH

  Dir.chdir(dir) do
    hint = prepare(cli, {}, success: false).last.strip
    raise "missing setup hint" unless hint.end_with?("Run ./script/setup in #{File.realpath(root)}")
    File.chmod(0o755, binary)
    File.binwrite(layer, "corrupt")
    raise "accepted corrupted CA layer" unless prepare(cli, {}, success: false).last.include?("capath.cpio")
    File.binwrite(layer, archive)
    # Exercise the separate disk path before the normal Alpine download.
    other = File.join(dir, "alternate home")
    script = 'puts Unspin::VM.prepare(rootfs: ARGV.fetch(0)) { |line| warn line }'
    prepared = %w[first second].map do |disk|
      env = {"UNSPIN_HOME" => other, "OFFLINE" => disk == "second" ? "1" : nil}
      path = File.join(dir, "#{disk}.erofs")
      File.write(path, disk)
      out, err, status = Open3.capture3(env, RbConfig.ruby, "-I#{root}/lib", "-runspin/vm", "-e", script, path)
      raise err unless status.success?
      out.strip
    end
    raise "unexpected downloads" unless File.readlines("#{other}/fetches", chomp: true) == ["unkernel.wasm"]
    raise "disk invalidated kernel" unless prepared.uniq.size == 1 && File.readlines("#{prepared.first}.calls").size == 1

    raise "wrong distro archive" unless File.binread(prepared.first).end_with?(extra + tail)
    File.binwrite(distro, "broken")
    _, error, status = Open3.capture3({"UNSPIN_HOME" => other}, RbConfig.ruby, "-I#{root}/lib",
                                     "-runspin/vm", "-e", script, "disk")
    raise "ignored corrupt distro archive" if status.success? || !error.include?("distro.cpio")
    File.binwrite(distro, extra)

    paths = 2.times.map { Thread.new { prepare(cli).first } }.map(&:value)
    wmir = paths.first
    raise "reused alternate profile" if File.basename(File.dirname(wmir)) == File.basename(File.dirname(prepared.first))
    raise "wrong initramfs" unless File.binread(wmir) == compiled
    raise "modified download" unless File.binread(Dir["#{home}/images/*/unkernel.wasm"].fetch(0)) == kernel
    raise "duplicate compilation or wrong default" unless paths.uniq.size == 1 && File.read("#{wmir}.calls") == "65536 16\n"
    raise "unexpected state" if File.exist?(".unspin") || File.exist?("#{root}/build/images")
    raise "duplicate downloads" unless File.readlines("#{home}/fetches").size == 2
    # The SMP kernel is a separate release asset. The eBPF build must be
    # provided locally and must not fall through to the upstream URL.
    smp = prepare(cli, kernel: "smp").first
    raise "wrong SMP compiler input" unless File.binread(smp) == compiled + "smp"
    raise "missing eBPF kernel accepted" unless prepare(cli, kernel: "ebpf", success: false).last.include?("UNSPIN_EBPF_KERNEL")
    invalid = {"UNSPIN_EBPF_KERNEL" => File.join(dir, "unkernel.wasm")}
    raise "accepted wrong eBPF kernel" unless prepare(cli, invalid, kernel: "ebpf", success: false).last.include?("SHA-256")
    env = {"UNSPIN_EBPF_KERNEL" => File.join(dir, "unkernel-ebpf.wasm"), "OFFLINE" => "1"}
    # A directory fork must pass the original verified file to its server.
    probe = <<~'RUBY'
      Dir.chdir(ARGV.fetch(0)) do
        file = Unspin::Images.ebpf_source
        raise unless Unspin::VM.environment.fetch("UNSPIN_EBPF_KERNEL") == file
        puts file
      end
    RUBY
    relative = {"UNSPIN_EBPF_KERNEL" => "unkernel-ebpf.wasm"}
    out, err, status = Open3.capture3(relative, RbConfig.ruby, "-I#{root}/lib", "-runspin/vm", "-e", probe, root, chdir: dir)
    raise "relative eBPF source lost: #{err}" unless status.success? && out.strip == File.realpath(env.fetch("UNSPIN_EBPF_KERNEL"))
    ebpf = prepare(cli, env, kernel: "ebpf").first
    raise "wrong eBPF compiler input" unless File.binread(ebpf) == compiled + "ebpf"
    raise "kernel cache collision" unless [wmir, smp, ebpf].uniq.size == 3
    {"default" => wmir, "smp" => smp, "ebpf" => ebpf}.each do |profile, expected|
      out, err = prepare(cli, {"OFFLINE" => "1"}, kernel: profile)
      raise "offline #{profile} reuse" unless out == expected && err.empty? && File.readlines("#{out}.calls").size == 1
    end
    raise "unexpected fetch" unless File.readlines("#{home}/fetches", chomp: true) == %w[unkernel.wasm alpine.erofs unkernel-smp.wasm]
    prepare(cli, invalid, kernel: "ebpf", success: false)
    prepare(cli, kernel: "unknown", success: false)
    raise "offline reuse" unless prepare(cli, {"OFFLINE" => "1"}).last.empty?
    # Updating the distro archive must not invalidate the Alpine cache.
    revised = extra + "more"
    File.binwrite(distro, revised)
    File.write(images, source.sub(Digest::SHA256.hexdigest(extra), Digest::SHA256.hexdigest(revised)))
    out, err, status = Open3.capture3({"UNSPIN_HOME" => other, "OFFLINE" => "1"}, RbConfig.ruby,
                                     "-I#{root}/lib", "-runspin/vm", "-e", script, "disk")
    raise err unless status.success?
    raise "stale distro cache" if out.strip == prepared.first || !File.binread(out.strip).end_with?(revised + tail)
    raise "changed Alpine cache" unless prepare(cli, {"OFFLINE" => "1"}).first == wmir
    File.write(images, source)
    File.binwrite(distro, extra)

    alpine = Dir["#{home}/images/*/alpine.erofs"].fetch(0)
    File.write(alpine, "bad")
    raise "network failure ignored" unless prepare(cli, {"OFFLINE" => "1"}, success: false).last.include?("failed to fetch")
    raise "corrupt download" unless prepare(cli, {"CORRUPT" => "x"}, success: false).last.include?("SHA-256 mismatch")
    raise "published unverified bytes" unless File.read(alpine) == "bad"
    prepare(cli)
    raise "repair failed" unless File.read(alpine) == "alpine.erofs"
    File.open(binary, "a") { |file| file.puts "# new VM" }
    prepare(cli, {"FAIL_PREPARE" => "1"}, success: false)
    raise "lost previous image" unless File.binread(wmir) == compiled
    fresh = prepare(cli, {"SPINEL_GC_HEADROOM_KB" => "4096", "SPINEL_GC_FULL_INTERVAL" => "0"}).first
    raise "stale VM" if fresh == wmir
    raise "ignored user override" unless File.readlines("#{fresh}.calls").last == "4096 0\n"
    File.write(fresh, "stale")
    prepare(cli)
    raise "unrepaired kernel" unless File.binread(fresh) == compiled
    File.link("#{fresh}.sha256", "other-file")
    raise "unsafe stamp" unless prepare(cli, {}, success: false).last.include?("invalid kernel stamp")

    # A guest layer revision must not reuse an old compiled kernel even
    # when neither the upstream images nor the compiler has changed.
    updated = archive + "more"
    File.binwrite(layer, updated)
    File.write(images, source.sub(Digest::SHA256.hexdigest(archive), Digest::SHA256.hexdigest(updated)))
    replacement = prepare(cli, {"OFFLINE" => "1"}).first
    raise "reused stale CA directory" if replacement == fresh
    raise "missing new archive" unless File.binread(replacement).end_with?(updated + tail)

    # Capture the actual launch environment without starting a guest.
    File.write(File.join(root, "lib/unspin/server.rb"), <<~'RUBY')
      class Unspin::Server
        def run
          config = JSON.parse(STDIN.gets)
          File.write("idle_gc", JSON.generate(config.fetch("idle_gc")))
          File.write("interval", ENV.fetch("SPINEL_GC_FULL_INTERVAL"))
          File.write("integer_runs", ENV.fetch("WARDITE_MIR_INTEGER_RUNS"))
          puts JSON.generate("code" => 0)
          0
        end
      end
    RUBY
    File.write("Unfile", <<~'RUBY')
      Unspin.configure do |config|
        config.vm.gc_full_interval = 8
        config.vm.template(:worker) do |vm|
          vm.gc_full_interval = 4096
          vm.idle_gc = true
        end
      end
    RUBY
    cases = [
      ["default", nil, "8", nil],
      ["worker", nil, "4096", "1"],
      ["worker", "0", "0", "0"]
    ]
    cases.each do |template, override, expected, runs|
      env = {"SPINEL_GC_FULL_INTERVAL" => override, "WARDITE_MIR_INTEGER_RUNS" => runs}
      out, err, status = Open3.capture3(env, cli, "up", "--quiet", "--template", template, "--name", template)
      raise "#{out}#{err}" unless status.success?
      raise "wrong GC interval for #{template}" unless File.read("interval") == expected
      raise "wrong integer runs setting for #{template}" unless File.read("integer_runs") == (runs || "1")
      raise "wrong idle GC for #{template}" unless File.read("idle_gc") == (template == "worker").to_s
    end
  end
end
puts "Verified downloads, concurrent preparation, cache invalidation and VM settings OK"
