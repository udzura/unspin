# frozen_string_literal: true

module Unspin
  class Config
    attr_accessor :image, :name, :persistent, :network
    attr_reader :scripts

    def initialize
      @image = "alpine"
      @name = "unspin"
      @persistent = true
      @network = false
      @scripts = []
    end

    def vm
      self
    end

    def share(host, guest = "/mnt/host", readonly: true)
      raise ArgumentError, "only one shared directory is supported" if @share
      raise ArgumentError, "only read-only shares are supported" unless readonly == true
      unless host.is_a?(String) && !host.empty? && File.directory?(host) && !File.symlink?(host)
        raise ArgumentError, "expected an existing host directory"
      end
      unless guest.is_a?(String) && guest.start_with?("/") && !guest.include?("\0") &&
             (guest.split("/", -1).drop(1) & ["", ".", ".."]).empty?
        raise ArgumentError, "expected an absolute guest directory"
      end
      @share = File.expand_path(host)
      @share_target = guest
    end

    def provision(kind, inline: nil, path: nil, privileged: true)
      raise ArgumentError, "only :shell provisioning is supported" unless kind.to_s == "shell"
      raise ArgumentError, "use exactly one of inline: or path:" unless inline.nil? != path.nil?
      unless privileged == true || privileged == false
        raise ArgumentError, "privileged: must be true or false"
      end
      script = path.nil? ? inline : File.read(path)
      raise ArgumentError, "expected a non-empty shell script" unless script.is_a?(String) && !script.strip.empty?
      @scripts << {"script" => script, "user" => privileged ? "0" : ""}
    end

    def settings
      raise ArgumentError, "only alpine is supported" unless image == "alpine"
      unless name.is_a?(String) && /\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z/.match?(name)
        raise ArgumentError, "expected a hostname of 1 to 63 letters, digits or hyphens"
      end
      raise ArgumentError, "persistent must be true or false" unless persistent == true || persistent == false
      raise ArgumentError, "network must be true or false" unless network == true || network == false
      {"name" => name, "image" => image, "persistent" => persistent,
       "network" => network, "scripts" => scripts, "share" => @share,
       "share_target" => @share_target}
    end
  end

  def self.configure
    raise ArgumentError, "use a single Unspin.configure block" if @config
    @config = Config.new
    yield @config
  end

  def self.read_config
    raise ArgumentError, "no Unfile here. Run unspin init first" unless File.file?("Unfile")
    @config = nil
    load File.expand_path("Unfile")
    raise ArgumentError, "missing Unspin.configure block" unless @config
    @config.settings
  ensure
    @config = nil
  end
end
