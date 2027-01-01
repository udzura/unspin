# frozen_string_literal: true

module Unspin
  # Inside the packaged CLI, __dir__ points into Fluxpinel's virtual file
  # table. RbConfig.ruby resolves the actual binary, including Homebrew links.
  BUNDLED = !defined?(Unspin::BUNDLED_UNFILE).nil?
  if BUNDLED
    COMMAND = RbConfig.ruby
    ROOT = File.expand_path("../libexec", File.dirname(COMMAND))
  else
    ROOT = File.expand_path("../..", __dir__)
    COMMAND = File.join(ROOT, "exe/unspin")
  end
end

require_relative "config"
require_relative "images"

module Unspin
  module VM
    if BUNDLED
      BINARY = File.join(ROOT, "bin/unspin-vm")
      KWNET = File.join(ROOT, "bin/kwnet")
    else
      BINARY = File.join(ROOT, "build/bin/unspin-vm")
      KWNET = File.join(ROOT, "vendor/wardite-unkernel/build/kwnet")
    end
    GUEST_DIR = File.join(ROOT, BUNDLED ? "guest" : "build/guest")
    CAPATH = File.join(GUEST_DIR, "capath.cpio")
    DISTRO = File.join(GUEST_DIR, "distro.cpio")
    ALPINE = File.join(Images::DIRECTORY, "alpine.erofs")

    def self.host_command(path, instance, rootfs: ALPINE, kernel: "default")
      command = [BINARY]
      command << "--smp" if kernel == "smp"
      if RUBY_PLATFORM.include?("darwin") && ENV["UNSPIN_ACTIVITY_MONITOR_NAMES"] != "0"
        # A separate argument makes the label visible in ps while preserving
        # argv[0] for tools that use pgrep -x unspin-vm.
        project = File.basename(Dir.pwd).scrub.gsub(/[[:cntrl:]]/, "?")
        command << "[#{project}.#{instance}]"
      end
      command << path << rootfs
    end

    # Apply runtime defaults before starting Spinel and Wardite.
    def self.environment(gc_full_interval: Config::DEFAULT_GC_FULL_INTERVAL)
      {
        # Only the selected template may opt in. Session sets this for its VM.
        "WARDITE_KWEMU_JIT" => nil,
        "UNSPIN_EBPF_KERNEL" => Images::EBPF_KERNEL,
        "SPINEL_WORKERS" => ENV.fetch("SPINEL_WORKERS", "2"),
        "WARDITE_MIR_WORKERS" => ENV.fetch("WARDITE_MIR_WORKERS", "1"),
        "WARDITE_MIR_INTEGER_RUNS" => ENV.fetch("WARDITE_MIR_INTEGER_RUNS", "1"),
        "SPINEL_GC_HEADROOM_KB" => ENV.fetch("SPINEL_GC_HEADROOM_KB", "65536"),
        "SPINEL_GC_FULL_INTERVAL" => ENV.fetch("SPINEL_GC_FULL_INTERVAL", gc_full_interval.to_s)
      }
    end

    def self.check_build
      return if File.executable?(BINARY)
      raise "missing unspin-vm. Reinstall unspin" if BUNDLED
      raise "missing unspin-vm. Run ./script/setup in #{ROOT}"
    end

    def self.check_network
      return if File.executable?(KWNET)
      raise "missing kwnet. Reinstall unspin" if BUNDLED
      raise "missing kwnet. Install libslirp and run script/build-network"
    end

    # Check before stopping a live target and again in the process that
    # boots the VM. Never fall back to ordinary NAT for a restricted guest.
    def self.network_options(config, phase: "runtime")
      return {net: false} unless Network.nic?(config.fetch("network"))
      policy = Network.from_settings(config, phase: phase).runtime_policy
      options = {net: true, kwnet_path: BUNDLED ? KWNET : nil}
      if policy
        require_relative "agent"
        raise "missing network relay. Reinstall unspin or run script/build-agent" unless File.size?(Agent::BINARY)
        options[:network_relay] = {agent: Agent::BINARY, via: policy[:via], allow: policy[:allow]}
      end
      check_network
      options
    end

    def self.check_kernel(kernel)
      raise ArgumentError, "unknown kernel #{kernel}" unless Images::KERNELS.key?(kernel)
      Images.ebpf_source if kernel == "ebpf"
    end

    def self.cache_path(archive_sha = Images::CAPATH_SHA256, kernel: "default")
      # Different VM builds must not replace each other's mapped kernels.
      digest = Images::DIGESTS.fetch(Images::KERNELS.fetch(kernel))
      key = Digest::SHA256.hexdigest(Digest::SHA256.file(BINARY).hexdigest +
                                     digest + archive_sha)
      File.join(Images::HOME, "cache", key, "unkernel.wmir")
    end

    def self.guest_archive(path, digest)
      bytes = File.binread(path) if File.file?(path) && !File.symlink?(path)
      return bytes if bytes && Digest::SHA256.hexdigest(bytes) == digest
      raise "missing or invalid #{File.basename(path)}. Reinstall unspin or run script/build-agent"
    end

    def self.compile_kernel(path, overlay, wasm)
      require_relative "initrd"
      Tempfile.create(["unkernel", ".wasm"], File.dirname(path)) do |file|
        file.binmode
        file.write(Initrd.append(File.binread(wasm), overlay))
        file.close
        pid = Process.spawn(environment, BINARY, "--compile-wmir", file.path, path,
                            in: File::NULL, out: STDERR)
        _, status = Process.wait2(pid)
        raise "failed to prepare unkernel.wmir (#{status}). Retry unspin prepare" unless status.success?
      end
    end

    # A caller supplying its own verified disk can reuse the same compiled
    # kernel offline. Fetch only the selected variant.
    def self.prepare(rootfs: ALPINE, kernel: "default", &progress)
      check_build
      check_kernel(kernel)
      Images.private_directory(Images::HOME)
      flags = File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open(File.join(Images::HOME, "prepare.lock"), flags, 0o600) do |lock|
        raise "invalid prepare lock" unless lock.stat.file? && lock.stat.nlink == 1
        raise "cannot lock image cache" unless lock.flock(File::LOCK_EX)
        name = Images::KERNELS.fetch(kernel)
        downloads = [name]
        if rootfs == ALPINE
          downloads << "alpine.erofs"
          archive, digest = CAPATH, Images::CAPATH_SHA256
        else
          archive, digest = DISTRO, Images::DISTRO_SHA256
        end
        Images.prepare(downloads, &progress)
        overlay = guest_archive(archive, digest)
        path = cache_path(digest, kernel: kernel)
        Images.private_directory(File.join(Images::HOME, "cache"))
        Images.private_directory(File.dirname(path))
        File.open("#{path}.sha256", flags, 0o600) do |stamp|
          raise "invalid kernel stamp" unless stamp.stat.file? && stamp.stat.nlink == 1
          return path if Images.valid?(path, stamp.read.strip)
          yield "Preparing unkernel.wmir..."
          compile_kernel(path, overlay, File.join(Images::DIRECTORY, name))
          stamp.rewind
          stamp.truncate(0)
          stamp.puts(Digest::SHA256.file(path).hexdigest)
        end
        path
      end
    end
  end
end
