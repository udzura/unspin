# frozen_string_literal: true

require "digest"
require "fileutils"
require "tempfile"

module Unspin
  module Images
    RELEASE = "v0.3.0-261211-8c60aa6"
    URL = "https://github.com/pithings/unkernel/releases/download/#{RELEASE}"
    SHA256 = {
      "unkernel.wasm" => "462be42ae29e3b0797dbb49fd55bf1a092d8b7f31c4dcd781c42038edd52d61b",
      "alpine.erofs" => "562fe5903b78ff621cb06ba89c16a07a62eb951fbbad3a2873975a09541c28bc"
    }.freeze
    KERNELS = {
      "default" => "unkernel.wasm", "smp" => "unkernel-smp.wasm", "ebpf" => "unkernel-ebpf.wasm"
    }.freeze
    DIGESTS = SHA256.merge(
      "unkernel-smp.wasm" => "39989e29104ca630eeeecc370f903150cbed52e8d14d886deb19db63293f3c49",
      # Built by udzura/unspin-images at 07cac6e, with the same initrd and kwemu ABI.
      "unkernel-ebpf.wasm" => "f99367bc18654e629e3ebc80087cfda79e5bf1eddc568b89ff5b3127072b5b40"
    ).freeze
    CAPATH_SHA256 = "c0e6d53a3ce83dfca7ca43812f04a73e5b1951a7c1e8518162dd9410adc6e361"
    DISTRO_SHA256 = "f5220b536eb467b70152752741c8056c2f144d4ef6eea8b3990e70696e70cbb5"
    HOME = File.expand_path(ENV.fetch("UNSPIN_HOME") { File.join(Dir.home, ".unspin") })
    DIRECTORY = File.join(HOME, "images", RELEASE)
    # Resolve once in the invoking project. A directory fork changes cwd
    # before it starts the server, which verifies this path again.
    EBPF_KERNEL = ENV["UNSPIN_EBPF_KERNEL"] && File.expand_path(ENV.fetch("UNSPIN_EBPF_KERNEL"))

    def self.for_kernel(kernel)
      name = KERNELS.fetch(kernel)
      {name => DIGESTS.fetch(name), "alpine.erofs" => SHA256.fetch("alpine.erofs")}
    end

    # The instrumented build is not part of the upstream release. Never
    # download an ordinary kernel in its place or accept an unverified file.
    def self.ebpf_source
      name = KERNELS.fetch("ebpf")
      digest = DIGESTS.fetch(name)
      path = EBPF_KERNEL
      if path
        raise "invalid UNSPIN_EBPF_KERNEL, expected SHA-256 #{digest}" unless valid?(path, digest)
        return path
      end
      candidates = [File.join(DIRECTORY, name)]
      if BUNDLED
        candidates << File.join(ROOT, "guest", name)
      else
        candidates << File.join(ROOT, "build/images", name)
        candidates << File.expand_path("../unspin-images/dist/unkernel.wasm", ROOT)
      end
      candidates.find { |file| valid?(file, digest) } ||
        raise("missing or invalid eBPF kernel. Set UNSPIN_EBPF_KERNEL to unspin-images/dist/unkernel.wasm (SHA-256 #{digest})")
    end

    def self.valid?(path, digest)
      !File.symlink?(path) && File.file?(path) && Digest::SHA256.file(path).hexdigest == digest
    end

    def self.private_directory(path)
      FileUtils.mkdir_p(path, mode: 0o700)
      stat = File.lstat(path)
      unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o022).zero?
        raise "expected a directory owned by the current user without public write access: #{path}"
      end
    end

    # A failed download must never replace a previous file. Old source
    # checkouts can seed the cache without connecting to GitHub.
    def self.prepare(names = SHA256.keys)
      private_directory(HOME)
      private_directory(File.dirname(DIRECTORY))
      private_directory(DIRECTORY)
      names.each do |name|
        digest = DIGESTS.fetch(name)
        path = File.join(DIRECTORY, name)
        ebpf = name == KERNELS.fetch("ebpf")
        local = ebpf ? ebpf_source : File.join(ROOT, "build/images", name)
        next if valid?(path, digest)
        Tempfile.create(name, DIRECTORY) do |file|
          file.close
          if ebpf || valid?(local, digest)
            FileUtils.copy_file(local, file.path)
          else
            yield "Downloading #{name} (#{RELEASE})"
            ok = system("curl", "--disable", "-fsSL", "--proto", "=https", "--retry", "2",
                        "--connect-timeout", "15", "-o", file.path, "#{URL}/#{name}")
            raise "failed to fetch #{name}. Check curl and your connection, then retry unspin prepare" unless ok
          end
          raise "SHA-256 mismatch for #{name}" unless valid?(file.path, digest)
          File.rename(file.path, path)
        end
      end
    end
  end
end
