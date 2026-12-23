# frozen_string_literal: true

module Unspin
  # Generate a standalone project from the validated device settings.
  # Relative source paths, host port bindings and provisioners do not
  # belong to a second VM. The running guest already has a hostname.
  class Fork
    attr_reader :settings

    def initialize(source, options)
      config = Config.new
      config.name = source.fetch("name")
      config.image = source.fetch("image")
      config.persistent = source.fetch("persistent")
      config.network = source.fetch("network")
      config.share(source.fetch("share"), source.fetch("share_target")) if source["share"]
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
        file.puts "  config.vm.persistent = #{@settings.fetch('persistent')}"
        file.puts "  config.vm.network = #{@settings.fetch('network')}"
        if @settings["share"]
          file.puts "  config.vm.share #{@settings.fetch('share').dump}, #{@settings.fetch('share_target').dump}"
        end
        @settings.fetch("forwards").each do |host, guest|
          file.puts "  config.vm.forward host: #{host}, guest: #{guest}"
        end
        file.puts "end"
      end
    end
  end
end
