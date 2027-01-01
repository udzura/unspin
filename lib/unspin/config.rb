# frozen_string_literal: true

require_relative "network"
require_relative "debian"

module Unspin
  # Lowercase keeps directory identities unambiguous on case-insensitive hosts.
  def self.identifier(value, kind)
    unless value.is_a?(String) && /\A[a-z0-9][a-z0-9_.-]{0,62}\z/.match?(value)
      raise ArgumentError, "invalid #{kind} name: #{value.inspect}"
    end
    value
  end

  class Config
    DEFAULT_GC_FULL_INTERVAL = 16
    DEFAULT_PROVISION_TIMEOUT = 600

    attr_accessor :image, :kernel, :name, :persistent, :gc_full_interval, :idle_gc
    attr_accessor :kwemu_jit, :wasi, :wasi_cache
    attr_reader :scripts, :provision_cache

    class ProvisionCacheOptions
      attr_accessor :inputs

      def initialize
        @inputs = []
      end

      def paths
        unless inputs.is_a?(Array) && inputs.all? { |path| path.is_a?(String) && !path.empty? }
          raise ArgumentError, "provision_cache.inputs must be an array of file paths"
        end
        inputs.map do |path|
          raise ArgumentError, "expected a provision cache input file: #{path}" unless File.file?(path)
          File.absolute_path(path)
        end.uniq.sort
      end
    end

    def initialize(network: nil)
      @network = network
      @image = "alpine"
      @kernel = "default"
      @name = "unspin"
      @persistent = true
      @gc_full_interval = DEFAULT_GC_FULL_INTERVAL
      @idle_gc = false
      @kwemu_jit = false
      @wasi = false
      @wasi_cache = false
      @forwards = []
      @scripts = []
      @provision_cache = ProvisionCacheOptions.new
    end

    # Replay device settings through the DSL validators. Never deserialize
    # shell provisioners or execute Ruby when reading saved guest state.
    def self.from_settings(source, forwards)
      config = new(network: Network.from_settings(source))
      config.name = source.fetch("name")
      config.image = source.fetch("image")
      config.kernel = source.fetch("kernel", "default")
      config.persistent = source.fetch("persistent")
      config.gc_full_interval = source["gc_full_interval"] if source.key?("gc_full_interval")
      config.idle_gc = source["idle_gc"] if source.key?("idle_gc")
      config.kwemu_jit = source.fetch("kwemu_jit", false)
      config.wasi = source.fetch("wasi", false)
      config.wasi_cache = source.fetch("wasi_cache", false)
      config.share(source.fetch("share"), source.fetch("share_target")) if source["share"]
      raise ArgumentError, "invalid forwarding rules" unless forwards.is_a?(Array)
      forwards.each do |rule|
        raise ArgumentError, "invalid forwarding rule" unless rule.is_a?(Array) && rule.size == 2
        host, guest = rule
        config.forward(host: host == "auto" ? :auto : host, guest: guest)
      end
      config
    end

    def vm
      self
    end

    def network=(value)
      case value
      when true then raise ArgumentError, "replace config.vm.network = true with config.vm.network :enabled"
      when false then raise ArgumentError, "use config.vm.network :disabled or omit the setting"
      else raise ArgumentError, Network::MIGRATE
      end
    end

    def network(mode = nil, &block)
      raise ArgumentError, "duplicate network setting" if @network
      @network = Network.new(mode, &block)
    end

    def forward(guest:, host:)
      ports = host == :auto ? [guest] : [host, guest]
      unless ports.all? { |port| port.is_a?(Integer) && port.between?(1, 65_535) }
        raise ArgumentError, "expected TCP ports from 1 to 65535 or host: :auto"
      end
      if host != :auto && @forwards.any? { |pair| pair.first == host }
        raise ArgumentError, "duplicate host port #{host}"
      end
      @forwards << [host == :auto ? "auto" : host, guest]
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

    def provision(kind, inline: nil, path: nil, privileged: true, timeout: DEFAULT_PROVISION_TIMEOUT)
      raise ArgumentError, "only :shell provisioning is supported" unless kind.to_s == "shell"
      raise ArgumentError, "use exactly one of inline: or path:" unless inline.nil? != path.nil?
      unless privileged == true || privileged == false
        raise ArgumentError, "privileged: must be true or false"
      end
      unless timeout.is_a?(Integer) && timeout.positive?
        raise ArgumentError, "provision timeout must be a positive integer in seconds"
      end
      script = path.nil? ? inline : File.read(path)
      raise ArgumentError, "expected a non-empty shell script" unless script.is_a?(String) && !script.strip.empty?
      @scripts << {"script" => script, "user" => privileged ? "0" : "", "timeout" => timeout}
    end

    def self.kernel_name(value)
      value = value.to_s if value.is_a?(Symbol)
      unless Images::KERNELS.key?(value)
        raise ArgumentError, "expected kernel default, smp or ebpf, got #{value.inspect}"
      end
      value
    end

    def settings(kernel: nil)
      selected = Config.kernel_name(self.kernel)
      selected = Config.kernel_name(kernel) unless kernel.nil?
      unless ["alpine", Debian::NAME].include?(image)
        raise ArgumentError, "only alpine and #{Debian::NAME} are supported"
      end
      unless name.is_a?(String) && /\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z/.match?(name)
        raise ArgumentError, "expected a hostname of 1 to 63 letters, digits or hyphens"
      end
      raise ArgumentError, "persistent must be true or false" unless persistent == true || persistent == false
      raise ArgumentError, "idle_gc must be true or false" unless idle_gc == true || idle_gc == false
      raise ArgumentError, "kwemu_jit must be true or false" unless kwemu_jit == true || kwemu_jit == false
      raise ArgumentError, "smp kernel does not support kwemu_jit" if selected == "smp" && kwemu_jit
      raise ArgumentError, "wasi must be true or false" unless wasi == true || wasi == false
      raise ArgumentError, "wasi_cache must be true or false" unless wasi_cache == true || wasi_cache == false
      raise ArgumentError, "wasi_cache requires config.vm.wasi = true" if wasi_cache && !wasi
      unless gc_full_interval.is_a?(Integer) && gc_full_interval.between?(0, 4096)
        raise ArgumentError, "gc_full_interval must be an integer from 0 to 4096"
      end
      network = @network || Network.new(:disabled)
      device = network.settings
      if image == Debian::NAME
        raise ArgumentError, "Debian requires the default kernel" unless selected == "default"
        raise ArgumentError, "Debian requires persistent = false" if persistent
        raise ArgumentError, "Debian requires network :disabled" if Network.nic?(device)
        raise ArgumentError, "Debian does not support shared directories" if @share
        raise ArgumentError, "Debian does not support WASI" if wasi
      end
      if !@forwards.empty? && !Network.nic?(device)
        raise ArgumentError, "port forwarding requires config.vm.network :enabled or :restricted"
      end
      {"name" => name, "image" => image, "kernel" => selected, "persistent" => persistent,
       "gc_full_interval" => gc_full_interval, "idle_gc" => idle_gc,
       "kwemu_jit" => kwemu_jit, "wasi" => wasi, "wasi_cache" => wasi_cache,
       "network" => device, "network_policies" => network.policies, "forwards" => @forwards,
       "provision_inputs" => provision_cache.paths,
       "scripts" => scripts, "share" => @share,
       "share_target" => @share_target}
    end
  end

  # Direct vm settings still describe the implicit default template.
  class Templates < Config
    def initialize
      super
      @templates = {}
    end

    def template(name = :default)
      name = name.to_s if name.is_a?(Symbol)
      key = Unspin.identifier(name, "template")
      raise ArgumentError, "duplicate template #{key}" if @templates.key?(key)
      raise ArgumentError, "expected a template block" unless block_given?
      @templates[key] = key == "default" ? self : Config.new
      yield @templates[key]
    end

    def resolve(key, kernel: nil)
      return settings(kernel: kernel) if key == "default"
      config = @templates[key]
      raise ArgumentError, "unknown template #{key}" unless config
      config.settings(kernel: kernel)
    end

    def validate
      settings
      @templates.each_value { |config| config.settings }
    end
  end

  def self.configure
    raise ArgumentError, "use a single Unspin.configure block" if @config
    @config = Templates.new
    yield @config
  end

  def self.read_config(template = "default", validate: false, kernel: nil)
    # File.file?("Unfile") alone also matches "unfile" on case-insensitive hosts.
    entries = Dir.children(".")
    path = %w[Unfile Unfile.rb unfile.rb].find { |name| entries.include?(name) && File.file?(name) }
    raise ArgumentError, "no Unfile here. Run unspin init first" unless path
    @config = nil
    load File.expand_path(path)
    raise ArgumentError, "missing Unspin.configure block" unless @config
    @config.validate if validate
    @config.resolve(template, kernel: kernel)
  ensure
    @config = nil
  end
end
