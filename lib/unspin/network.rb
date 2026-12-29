# frozen_string_literal: true

module Unspin
  class Network
    VERSION = 1
    MODES = [:disabled, :enabled, :restricted].freeze
    MIGRATE = "use config.vm.network :enabled or config.vm.network :disabled".freeze

    # Only saved settings may contain the old boolean representation.
    def self.saved_mode(value)
      return :enabled if value == true
      return :disabled if value == false
      unless value.is_a?(Hash) && value.size == 2 && value["version"].eql?(VERSION)
        raise ArgumentError, "invalid or unsupported saved network settings"
      end
      mode = MODES.find { |m| m.to_s == value["mode"] }
      raise ArgumentError, "unknown saved network mode" unless mode
      mode
    end

    def self.normalize(value)
      new(saved_mode(value)).settings
    end

    def self.nic?(value)
      saved_mode(value) != :disabled
    end

    # A builder selects setup explicitly. Saved guests only carry runtime.
    # Replay the selected policy through the same validators as an Unfile.
    def self.from_settings(source, phase: "runtime")
      mode = saved_mode(source.fetch("network"))
      network = new(mode)
      policies = source["network_policies"]
      unless mode == :restricted
        if !policies.nil? && policies != {"runtime" => nil, "setup" => nil}
          raise ArgumentError, "unexpected network policies"
        end
        return network
      end

      data = policies[phase] if policies.is_a?(Hash)
      unless data.is_a?(Hash) && data["allow"].is_a?(Array) && data["deny"].is_a?(Array)
        raise ArgumentError, "missing or invalid #{phase} network policy"
      end
      if data["via"] == "vsock"
        raise ArgumentError, "saved #{phase} policy uses via :vsock. Rebuild the guest with libslirp"
      end
      data["allow"].each { |name, port| network.allow(name, port: port) }
      data["deny"].each { |name, port| network.deny(name, port: port) }
      unless network.policies.fetch("runtime") == data
        raise ArgumentError, "invalid #{phase} network policy"
      end
      network
    end

    def initialize(mode, &block)
      raise ArgumentError, "expected a network mode. #{MIGRATE}" unless MODES.include?(mode)
      raise ArgumentError, "network :disabled takes no block" if mode == :disabled && block
      @mode = mode
      @runtime = Policy.new if mode == :restricted
      block.call(self) if block
    end

    def settings
      {"version" => VERSION, "mode" => @mode.to_s}
    end

    def interface_name=(_name)
      raise ArgumentError, "network interface_name is not supported yet"
    end

    def mtu=(_mtu)
      raise ArgumentError, "network mtu is not supported yet"
    end

    def via(backend)
      policy(:via).via(backend)
    end

    def allow(host, port:)
      policy(:allow).allow(host, port: port)
    end

    def deny(host, port:)
      policy(:deny).deny(host, port: port)
    end

    def on_setup
      policy(:on_setup)
      raise ArgumentError, "expected an on_setup block" unless block_given?
      raise ArgumentError, "duplicate on_setup" if @setup
      @setup = Policy.new
      yield @setup
    end

    # Resolve after the full template has been evaluated. A declaration
    # after on_setup is inherited just like one before it.
    def policies
      runtime = runtime_policy
      setup = setup_policy
      if runtime
        names = (runtime[:allow] | setup[:allow]).map(&:first).uniq
        raise ArgumentError, "too many distinct network names (maximum 223)" if names.size > 223
      end
      {"runtime" => serialize(runtime), "setup" => serialize(setup)}
    end

    def runtime_policy
      @runtime&.resolve
    end

    # Only a transient builder may use setup rules. Ordinary up, provision
    # on a running guest and restored guests retain the runtime policy.
    def setup_policy
      @setup ? @setup.resolve(runtime_policy) : runtime_policy
    end

    private

    # Use the same representation in the foreground builder, JSON daemon
    # protocol, provision key and saved runtime settings.
    def serialize(policy)
      return unless policy
      {"via" => policy[:via].to_s, "allow" => policy[:allow], "deny" => policy[:deny]}
    end

    def policy(option)
      @runtime || raise(ArgumentError, "#{option} requires network :restricted")
    end

    # Only these operations can vary between provisioning and normal use.
    class Policy
      def initialize
        @allow = []
        @deny = []
      end

      # Accept explicit libslirp in existing Unfiles and generated forks.
      def via(backend)
        if backend == :vsock
          raise ArgumentError, "via :vsock is no longer supported. Remove it to use libslirp"
        end
        raise ArgumentError, "expected via :slirp" unless backend == :slirp
        raise ArgumentError, "duplicate via" if @via
        @via = backend
      end

      def allow(host, port:)
        @allow << endpoint(host, port)
      end

      def deny(host, port:)
        @deny << endpoint(host, port)
      end

      def resolve(parent = {allow: [], deny: []})
        deny = (parent[:deny] | @deny).sort
        allow = ((parent[:allow] | @allow) - deny).sort
        {via: :slirp, allow: allow, deny: deny}
      end

      private

      def endpoint(host, port)
        unless host.is_a?(String) && host.ascii_only? && host.bytesize.between?(1, 253) &&
               !/\A[0-9.]+\z/.match?(host) &&
               host.split(".", -1).all? { |label| /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i.match?(label) }
          raise ArgumentError, "expected an exact hostname"
        end
        unless port.is_a?(Integer) && port.between?(1, 65_535)
          raise ArgumentError, "expected a TCP port from 1 to 65535"
        end
        [host.downcase, port]
      end
    end
  end
end
