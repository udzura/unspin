# frozen_string_literal: true

module Unspin
  module Snapshots
    DIRECTORY = File.join(STATE, "snapshots")
    NAME = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/
    SETTINGS = %w[
      name image kernel persistent network share share_target gc_full_interval idle_gc
      kwemu_jit wasi wasi_cache
    ].freeze

    def self.validate(name)
      raise ArgumentError, "invalid snapshot name" unless name && NAME.match?(name)
      name
    end

    def self.private_directory(path)
      stat = File.lstat(path)
      unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o077).zero?
        raise "expected a private directory at #{path} (mode 0700)"
      end
    end

    def self.path(name, create: false)
      validate(name)
      unless Instance.directory?(STATE) && Instance.directory?(DIRECTORY, create: create)
        raise "no such snapshot: #{name}"
      end
      File.expand_path(name, DIRECTORY)
    end

    def self.list
      return [] unless Instance.directory?(STATE) && Instance.directory?(DIRECTORY)
      Dir.children(DIRECTORY).sort.select do |name|
        next false unless NAME.match?(name)
        dir = File.join(DIRECTORY, name)
        File.lstat(dir).directory? && File.file?(File.join(dir, "manifest.json"))
      end
    end

    def self.delete(name)
      dir = path(name)
      private_directory(dir)
      entries = Dir.children(dir)
      allowed = %w[manifest.json memory.bin disk.bin]
      unless entries.include?("manifest.json") && (entries - allowed).empty?
        raise "unexpected snapshot contents"
      end
      files = entries.map { |file| File.join(dir, file) }
      files.each do |file|
        stat = File.lstat(file)
        raise "refusing to remove #{file}" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
      end
      files.each { |file| File.unlink(file) }
      Dir.rmdir(dir)
    end

    def self.check_kernel!(kernel)
      raise ArgumentError, "smp kernel does not support snapshot or restore" if kernel == "smp"
    end

    def self.settings(config)
      images = config.fetch("image") == Debian::NAME ? Debian.images : Images.for_kernel(config.fetch("kernel"))
      saved = SETTINGS.to_h { |key| [key, config.fetch(key)] }.merge("images" => images)
      if Network.saved_mode(saved.fetch("network")) == :restricted
        saved["network_policies"] = {"runtime" => config.fetch("network_policies").fetch("runtime")}
      end
      saved
    end

    def self.metadata(config, console)
      check_kernel!(config.fetch("kernel"))
      origin = {"source" => config.fetch("instance"), "template" => config.fetch("template"),
                "forwards" => config.fetch("forwards")}
      {"settings" => settings(config), "origin" => origin, "console" => [console].pack("m0")}
    end

    def self.open(dir)
      require_relative "../../vendor/wardite-unkernel/lib/wardite/unkernel/snapshot"
      raise "no such snapshot: #{File.basename(dir)}" unless File.exist?(dir)
      Wardite::Unkernel::Snapshot.new(dir)
    end

    def self.describe(name)
      dir = path(name)
      metadata = open(dir).metadata
      origin = metadata.fetch("origin", {})
      size = 0
      %w[manifest.json memory.bin disk.bin].each do |file|
        entry = File.join(dir, file)
        next unless File.exist?(entry)
        stat = File.lstat(entry)
        raise "invalid snapshot file" unless stat.file?
        size += stat.size
      end
      {"name" => name, "source" => origin["source"], "template" => origin["template"],
       "kernel" => metadata.fetch("settings").fetch("kernel", "default"), "size_bytes" => size}
    end

    def self.verify(name)
      dir = path(name)
      [dir, verify_path(dir, legacy: true).merge("from" => name)]
    end

    # The caller selects a path inside its private store. Only named saves
    # may need the original Unfile to recover pre-metadata settings.
    def self.verify_path(dir, legacy: false)
      state = open(dir)
      # Older snapshots used the default kernel with these features disabled.
      saved = {"kernel" => "default", "kwemu_jit" => false, "wasi" => false,
               "wasi_cache" => false}.merge(state.metadata.fetch("settings"))
      check_kernel!(saved.fetch("kernel"))
      saved["network"] = Network.normalize(saved.fetch("network"))
      state.metadata.fetch("console").unpack1("m0")
      origin = state.metadata["origin"]
      restricted = Network.saved_mode(saved["network"]) == :restricted
      if restricted
        unless origin && state.services["network_relay"].is_a?(Hash)
          raise "missing restricted network snapshot state"
        end
      elsif state.services.key?("network_relay")
        raise "unexpected restricted network snapshot state"
      end
      if origin
        template = Unspin.identifier(origin.fetch("template"), "template")
        Unspin.identifier(origin.fetch("source"), "instance")
        config = Config.from_settings(saved, origin.fetch("forwards")).settings
      else
        raise "snapshot lacks origin metadata" unless legacy
        # Older saves lack the template and forwarding policy. Continue to
        # require the matching Unfile and take port bindings from it.
        template = "default"
        config = Unspin.read_config(template)
      end
      expected = settings(config)
      # Older snapshots may predate either of the host GC options.
      expected.delete("gc_full_interval") unless saved.key?("gc_full_interval")
      expected.delete("idle_gc") unless saved.key?("idle_gc")
      raise "snapshot does not match settings or images" unless saved == expected
      guest = config.fetch("image") == Debian::NAME ? "distro" : config.fetch("image")
      devices = {"guest" => guest, "data" => config["persistent"],
                 "net" => Network.nic?(config.fetch("network")).to_s}
      devices["network_relay"] = 1 if restricted
      devices["share"] = [config["share"], config["share_target"]] if config["share"]
      raise "snapshot device mismatch" unless state.devices == devices
      state.verify!
      config.merge("template" => template, "scripts" => [])
    end

    # Run the new guest against a private disk. Switch the project over
    # only after a command has completed over the restored transport.
    def self.with_working_disk(instance)
      if File.exist?(instance.disk) || File.symlink?(instance.disk)
        previous = File.open(instance.disk, File::RDONLY | File::NOFOLLOW | File::NONBLOCK)
        stat = previous.stat
        raise "invalid project disk" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
        raise "disk already in use" unless previous.flock(File::LOCK_EX | File::LOCK_NB)
      end
      Dir.mktmpdir(".restore-", instance.dir) do |dir|
        disk = File.join(dir, "data.ext4")
        yield disk
        File.rename(disk, instance.disk)
      end
    ensure
      previous&.close
    end
  end
end
