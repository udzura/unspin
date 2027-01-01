# frozen_string_literal: true

require_relative "guest"

module Unspin
  # A foreground VM with no instance lock, control socket or reusable disk.
  class SnapshotBuilder
    def initialize(config, &progress)
      Snapshots.check_kernel!(config.fetch("kernel"))
      @config = config.merge("instance" => "provision")
      @progress = progress
    end

    def build(name)
      VM.check_kernel(@config.fetch("kernel"))
      Instance.directory?(STATE, create: true)
      target = Snapshots.path(name, create: true)
      check_unused(target)
      stage(Snapshots::DIRECTORY) do |staged|
        Snapshots.verify_path(staged)
        check_unused(target)
        File.rename(staged, target)
      end
    end

    # Only hand off a completed save after shutdown. The owner of the
    # private store verifies and renames it before this block returns.
    def stage(directory)
      VM.check_build
      VM.network_options(@config, phase: "setup")
      # Install both explicitly so an interrupted build unwinds the guest
      # and the private directory even when the launcher resets SIGINT.
      interrupt = Signal.trap("INT") { Thread.main.raise Interrupt }
      terminate = Signal.trap("TERM") { Thread.main.raise Interrupt }
      Dir.mktmpdir(".provision-", directory) do |dir|
        staged = File.join(dir, "snapshot")
        result = with_diagnostics(dir) { capture(dir, staged) }
        yield staged if result.fetch("code").zero?
        result
      end
    ensure
      Signal.trap("TERM", terminate) if terminate
      Signal.trap("INT", interrupt) if interrupt
    end

    private

    def check_unused(target)
      raise Errno::EEXIST, target if File.exist?(target) || File.symlink?(target)
    end

    # The foreground builder has no persistent host log. In quiet mode
    # buffer VM diagnostics in its private directory until shutdown.
    def with_diagnostics(dir)
      return yield unless @config["quiet"]
      File.open(File.join(dir, "host.log"), "w+x", 0o600) do |file|
        original = $stderr
        begin
          $stderr = file
          result = yield
        ensure
          $stderr = original
          unless result && result.fetch("code").zero?
            file.rewind
            IO.copy_stream(file, original)
          end
        end
      end
    end

    def capture(dir, staged)
      disk = File.join(dir, "data.ext4") if @config.fetch("persistent")
      guest = Guest.new(@config, builder: true, &@progress)
      # Keep the template NIC and requested mappings in the snapshot. Only
      # the eventual fork or restore may bind those ports on the host.
      result = guest.cold_boot(guest.prepare, disk, forwards: [])
      return result unless result.fetch("code").zero?

      sync = guest.vm.exec("sync", user: "0")
      raise "sync failed: #{sync.stderr}" unless sync.success?
      guest.snapshot(staged)
      result
    ensure
      Thread.handle_interrupt(Interrupt => :never) { guest&.shutdown }
    end
  end
end
