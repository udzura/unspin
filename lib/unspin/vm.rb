# frozen_string_literal: true

module Unspin
  ROOT = File.expand_path("../..", __dir__)

  module VM
    BINARY = File.join(ROOT, "build/bin/unspin-vm")
    WASM = File.join(ROOT, "build/images/unkernel.wasm")
    WMIR = File.join(ROOT, "build/images/unkernel.wmir")
    ALPINE = File.join(ROOT, "build/images/alpine.erofs")

    # Spinel reads these before the compiled Ruby entry point runs.
    def self.environment
      {
        "SPINEL_WORKERS" => ENV.fetch("SPINEL_WORKERS", "2"),
        "WARDITE_MIR_WORKERS" => ENV.fetch("WARDITE_MIR_WORKERS", "1"),
        "SPINEL_GC_HEADROOM_KB" => ENV.fetch("SPINEL_GC_HEADROOM_KB", "65536")
      }
    end

    def self.check_build
      return if File.executable?(BINARY) && File.file?(WASM)
      raise "missing VM or kernel. Run ./setup in #{ROOT}"
    end

    def self.prepare
      check_build
      require "digest"
      # Projects share this image. Serialize writers on the stamp, since
      # Wardite publishes the WMIR itself by replacing its inode atomically.
      flags = File::RDWR | File::CREAT | File::NOFOLLOW
      File.open("#{WMIR}.sha256", flags, 0o600) do |stamp|
        stat = stamp.stat
        raise "invalid kernel stamp" unless stat.file? && stat.nlink == 1
        raise "cannot lock kernel stamp" unless stamp.flock(File::LOCK_EX)
        inputs = [BINARY, WASM].map { |path| Digest::SHA256.file(path).hexdigest }
        if File.file?(WMIR) && !File.symlink?(WMIR) && stamp.read == signature(inputs)
          return WMIR
        end

        yield "Preparing unkernel.wmir..." if block_given?
        pid = Process.spawn(environment, BINARY, "--compile-wmir", WASM, WMIR,
                            in: File::NULL, out: STDERR)
        _, status = Process.wait2(pid)
        unless status.success?
          raise "failed to prepare unkernel.wmir (#{status}). Check ./setup and run unspin prepare"
        end
        stamp.rewind
        stamp.truncate(0)
        stamp.write(signature(inputs))
      end
      WMIR
    end

    def self.signature(inputs)
      (inputs + [Digest::SHA256.file(WMIR).hexdigest]).join("\n") + "\n"
    end
    private_class_method :signature
  end
end
