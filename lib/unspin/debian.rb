# frozen_string_literal: true

require_relative "images"

module Unspin
  # A single local fixture, built by examples/debian/prepare. No tag or path
  # from the Unfile is passed to the VM.
  module Debian
    NAME = "debian-trixie-slim"
    DISK = File.join(Images::HOME, "fixtures", "debian-trixie-slim-arm64.erofs")
    SHA256 = "813a24fed9648498e620830757b5729ed2e02639c6dd082da1e433ee899a058c"
    IMAGE = "2e26d21d6226b87d5d2f9f4a924863a6aea01c0eda2aeda84c9cbcb35d58baeb"
    DISTRO = "oci#{IMAGE[0, 24]}"

    def self.images
      {"unkernel.wasm" => Images::SHA256.fetch("unkernel.wasm"),
       File.basename(DISK) => SHA256, "distro.cpio" => Images::DISTRO_SHA256}
    end

    def self.verify_disk!(path = DISK)
      return if Images.valid?(path, SHA256)
      raise "missing or invalid Debian disk #{path}. Run examples/debian/prepare with the same UNSPIN_HOME"
    end

    def self.check_root(vm)
      # An unkernel fallback shell can service commands too. Check the actual
      # mounts, not just files copied into the image by the build script.
      probe = vm.exec("/bin/sh", "-c", "cat /run/kw-base && cat /proc/mounts && readlink /proc/1/exe",
                      user: "0", timeout: 20)
      lines = probe.stdout.lines(chomp: true)
      expected = ["name=#{DISTRO}", "image=#{IMAGE}", "upper=tmpfs", "dev=/dev/wda",
                  "fstype=erofs", "/run/kw-lower/bin/busybox"]
      lower = lines.any? { |line| line.start_with?("/dev/wda /run/kw-lower/kw/distro erofs ro,") }
      root = lines.any? do |line|
        line.start_with?("overlay / overlay rw,") && line.include?(",lowerdir=/kw/layer:/kw/distro,")
      end
      unless probe.success? && (expected - lines).empty? && lower && root
        reason = lines.find { |line| line.start_with?("why=") }
        raise "Debian root check failed (#{reason || 'no /run/kw-base'}). See the boot log"
      end
      uid = vm.exec("id", "-u", timeout: 20)
      raise "Debian requires a default user with UID 1000" unless uid.success? && uid.stdout == "1000\n"
      true
    end
  end
end
