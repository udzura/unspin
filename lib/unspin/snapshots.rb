# frozen_string_literal: true

module Unspin
  module Snapshots
    DIRECTORY = File.join(STATE, "snapshots")
    NAME = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/
    SETTINGS = %w[name image persistent network share share_target].freeze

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
      Dir.mkdir(DIRECTORY, 0o700) if create && !File.exist?(DIRECTORY)
      private_directory(DIRECTORY)
      File.expand_path(name, DIRECTORY)
    rescue Errno::ENOENT
      raise "no such snapshot: #{name}"
    end

    def self.list
      return [] unless File.exist?(DIRECTORY) || File.symlink?(DIRECTORY)
      private_directory(DIRECTORY)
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

    # The Unfile authorizes host resources. Provisioners are never included
    # in the snapshot, and current host port mappings can be changed.
    def self.settings(config)
      SETTINGS.to_h { |key| [key, config.fetch(key)] }.merge("images" => Images::SHA256)
    end

    def self.verify(name, config)
      require_relative "../../vendor/packages/wardite-unkernel-0.3.0/lib/wardite/unkernel/snapshot"
      dir = path(name)
      raise "no such snapshot: #{name}" unless File.exist?(dir)
      state = Wardite::Unkernel::Snapshot.new(dir)
      unless state.metadata.fetch("settings") == settings(config)
        raise "snapshot does not match the current Unfile or images"
      end
      state.verify!
      dir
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
