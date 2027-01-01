# frozen_string_literal: true

module Unspin
  STATE = ".unspin"

  # Keep the original default paths, including its lock and live control socket.
  # All paths stay relative to the project even when a named guest is selected.
  class Instance
    DIRECTORY = File.join(STATE, "vms")

    attr_reader :name, :dir

    def initialize(name = "default")
      @name = Unspin.identifier(name, "instance")
      @dir = @name == "default" ? STATE : File.join(DIRECTORY, @name)
    end

    def disk = File.join(dir, "data.ext4")
    def log = File.join(dir, "host.log")
    def boot_log = File.join(dir, "boot.log")
    def socket = File.join(dir, "control.sock")
    def lock = File.join(dir, "lock")
    def manifest = File.join(dir, "instance.json")

    def self.directory?(path, create: false)
      if create
        begin
          Dir.mkdir(path, 0o700)
        rescue Errno::EEXIST
          # Check every component, including a concurrently created directory.
        end
      end
      stat = File.lstat(path)
      unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o077).zero?
        raise "expected a private directory at #{path} owned by the current user (mode 0700)"
      end
      true
    rescue Errno::ENOENT
      raise if create
      false
    end

    def directory?(create: false)
      return false unless Instance.directory?(STATE, create: create)
      return true if dir == STATE
      Instance.directory?(DIRECTORY, create: create) && Instance.directory?(dir, create: create)
    end

    def connect
      raise "invalid control socket" if File.symlink?(socket)
      UNIXSocket.new(socket)
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      nil
    end

    def metadata
      return unless directory?
      # Older projects have a disk or socket but no instance.json.
      if name == "default" && !File.exist?(manifest) && (File.exist?(disk) || File.socket?(socket))
        return {"template" => "default", "kernel" => "default", "ports" => []}
      end
      File.open(manifest, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        stat = file.stat
        raise "invalid instance file" unless stat.file? && stat.uid == Process.uid && stat.nlink == 1
        info = JSON.parse(file.read)
        Unspin.identifier(info.fetch("template"), "template")
        # Old instance and detached boot records predate kernel selection.
        info["kernel"] = Config.kernel_name(info.fetch("kernel", "default"))
        if info["boot"] && info["boot"].fetch("kernel", "default") != info["kernel"]
          raise "inconsistent instance and boot kernels"
        end
        info
      end
    rescue Errno::ENOENT
      nil
    end

    def check_unused!
      return unless directory?
      if metadata || File.exist?(disk) || File.symlink?(disk) || File.socket?(socket)
        raise ArgumentError, "instance #{name} already exists"
      end
    end

    # Publish only once the guest is ready. Never persist provisioner bodies.
    def record(config)
      info = {"template" => config.fetch("template"), "ports" => config.fetch("ports"),
              "kernel" => config.fetch("kernel")}
      info["kernel_override"] = true if config["kernel_override"]
      info["from"] = config["from"]
      if config["detached"]
        info["boot"] = Snapshots.settings(config).merge("forwards" => config.fetch("forwards"))
      end
      Tempfile.create(".instance", dir) do |file|
        file.write(JSON.generate(info))
        file.close
        File.rename(file.path, manifest)
      end
    end

    def self.list
      return [] unless directory?(STATE)
      names = ["default"]
      names.concat(Dir.children(DIRECTORY).sort) if directory?(DIRECTORY)
      rows = []
      names.each do |name|
        instance = new(name)
        info = instance.metadata
        next unless info
        connection = instance.connect
        connection&.close
        rows << {"name" => name, "template" => info.fetch("template"), "kernel" => info.fetch("kernel"),
                 "state" => connection ? "running" : "stopped", "from" => info["from"],
                 "ports" => connection ? info.fetch("ports") : []}
      end
      rows
    end
  end
end
