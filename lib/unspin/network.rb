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
      check_supported(mode)
      mode
    end

    def self.normalize(value)
      new(saved_mode(value)).settings
    end

    def self.check_supported(mode)
      if mode == :restricted
        raise ArgumentError, "network :restricted is unavailable until traffic rules can be enforced"
      end
    end

    def self.nic?(value)
      saved_mode(value) == :enabled
    end

    def initialize(mode, &block)
      raise ArgumentError, "expected a network mode. #{MIGRATE}" unless MODES.include?(mode)
      raise ArgumentError, "network :disabled takes no block" if mode == :disabled && block
      @mode = mode
      @runtime = Policy.new if mode == :restricted
      block.call(self) if block
    end

    def settings
      Network.check_supported(@mode)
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
      {"runtime" => runtime_policy, "setup" => setup_policy}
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

    def policy(option)
      @runtime || raise(ArgumentError, "#{option} requires network :restricted")
    end

    # Only these operations can vary between provisioning and normal use.
    class Policy
      def initialize
        @allow = []
        @deny = []
      end

      def via(backend)
        raise ArgumentError, "expected via :slirp or :vsock" unless [:slirp, :vsock].include?(backend)
        raise ArgumentError, "duplicate via" if @via
        @via = backend
      end

      def allow(host, port:)
        @allow << endpoint(host, port)
      end

      def deny(host, port:)
        @deny << endpoint(host, port)
      end

      def resolve(parent = {via: :slirp, allow: [], deny: []})
        deny = (parent[:deny] | @deny).sort
        allow = ((parent[:allow] | @allow) - deny).sort
        {via: @via || parent[:via], allow: allow, deny: deny}
      end

      private

      def endpoint(host, port)
        unless host.is_a?(String) && host.bytesize.between?(1, 253) &&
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
