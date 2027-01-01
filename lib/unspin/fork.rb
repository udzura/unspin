# frozen_string_literal: true

module Unspin
  # A named fork gets fresh bindings for the original services. The
  # standalone directory form keeps its original opt-in forwarding.
  class Fork
    attr_reader :settings

    def initialize(source, options, named: false)
      forwards = []
      if named && options.empty?
        forwards = source.fetch("forwards").map { |_, guest| ["auto", guest] }
      end
      config = Config.from_settings(source, forwards)
      options.each_slice(2) do |flag, mapping|
        match = /\A(\d+):(\d+)\z/.match(mapping.to_s)
        raise ArgumentError, "expected --forward HOST:GUEST" unless flag == "--forward" && match
        config.forward(host: match[1].to_i, guest: match[2].to_i)
      end
      @settings = config.settings
    end

    def create(dir)
      # Require an unused name. Never replace an existing Unfile, follow a
      # destination symlink or borrow a project's lock and writable disk.
      Dir.mkdir(dir, 0o700)
      File.open(File.join(dir, ".gitignore"), "wx", 0o600) { |file| file.puts ".unspin/" }
      File.open(File.join(dir, "Unfile"), "wx", 0o600) do |file|
        file.puts "Unspin.configure do |config|"
        file.puts "  config.vm.name = #{@settings.fetch('name').dump}"
        file.puts "  config.vm.image = #{@settings.fetch('image').dump}"
        file.puts "  config.vm.kernel = :#{@settings.fetch('kernel')}"
        file.puts "  config.vm.persistent = #{@settings.fetch('persistent')}"
        write_network(file)
        file.puts "  config.vm.gc_full_interval = #{@settings.fetch('gc_full_interval')}"
        file.puts "  config.vm.idle_gc = #{@settings.fetch('idle_gc')}"
        file.puts "  config.vm.kwemu_jit = #{@settings.fetch('kwemu_jit')}"
        file.puts "  config.vm.wasi = #{@settings.fetch('wasi')}"
        file.puts "  config.vm.wasi_cache = #{@settings.fetch('wasi_cache')}"
        if @settings["share"]
          file.puts "  config.vm.share #{@settings.fetch('share').dump}, #{@settings.fetch('share_target').dump}"
        end
        @settings.fetch("forwards").each do |host, guest|
          file.puts "  config.vm.forward host: #{host}, guest: #{guest}"
        end
        file.puts "end"
      end
    end

    private

    def write_network(file)
      mode = Network.saved_mode(@settings.fetch("network"))
      return file.puts("  config.vm.network :#{mode}") unless mode == :restricted

      policy = @settings.fetch("network_policies").fetch("runtime")
      file.puts "  config.vm.network :restricted do |net|"
      %w[allow deny].each do |rule|
        policy.fetch(rule).each do |host, port|
          file.puts "    net.#{rule} #{host.dump}, port: #{port}"
        end
      end
      file.puts "  end"
    end
  end
end
