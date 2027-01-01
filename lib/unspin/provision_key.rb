# frozen_string_literal: true

require "digest"
require "json"

require_relative "vm"
require_relative "instance"
require_relative "snapshots"

module Unspin
  # Fingerprint the evaluated template. Never load the Unfile or a shell
  # provisioner a second time when building the guest.
  class ProvisionKey
    VERSION = 1

    attr_reader :digest, :parts

    def initialize(config, binary: VM::BINARY)
      @binary = binary
      @inputs = config.fetch("provision_inputs")
      @stamps = stamps
      settings = Snapshots.settings(config)
      # Keep cache keys generated before kernel selection valid for default.
      settings.delete("kernel") if settings.fetch("kernel") == "default"
      # Keep component digests for miss diagnostics without saving the
      # script bodies, input paths or values in the cache index.
      @parts = {
        "vm" => Digest::SHA256.file(binary).hexdigest,
        "images" => hash_value(settings.fetch("images").merge("capath.cpio" => Images::CAPATH_SHA256)),
        "template" => hash_value(config.fetch("template")),
        "network" => hash_value([settings.fetch("network"), config.fetch("network_policies")]),
        "settings" => hash_value(settings.except("network", "network_policies", "images")),
        "provisioners" => hash_value(config.fetch("scripts").map { |s| [s.fetch("user"), s.fetch("script")] }),
        "inputs" => hash_value(input_files)
      }.freeze
      @digest = hash_value([VERSION, @parts])
    end

    # A builder can read shared files long after key calculation, including
    # while another process holds the lock. Abort if the inputs have moved.
    def verify!
      unless @parts["inputs"] == hash_value(input_files) &&
             @parts["vm"] == Digest::SHA256.file(@binary).hexdigest && @stamps == stamps
        raise "provision cache inputs changed during startup. Retry unspin up --fast-provision"
      end
    end

    private

    def hash_value(value)
      Digest::SHA256.hexdigest(JSON.generate(value))
    end

    # Detect replacement during a build even if the original bytes return.
    # Timestamps and inode numbers do not affect reuse across invocations.
    def stamps
      [@binary, *@inputs].map do |path|
        stat = File.stat(path)
        [stat.dev, stat.ino, stat.ctime, stat.mtime]
      end
    end

    def input_files
      @inputs.map do |path|
        File.open(path, File::RDONLY | File::NONBLOCK) do |file|
          raise "expected a regular provision cache input: #{path}" unless file.stat.file?
          digest = Digest::SHA256.new
          while (chunk = file.read(1 << 20))
            digest.update(chunk)
          end
          [path, digest.hexdigest]
        end
      end
    end
  end
end
