# frozen_string_literal: true

require_relative "guest"

module Unspin
  # A foreground VM with no instance lock, control socket or reusable disk.
  class SnapshotBuilder
    def initialize(config, &progress)
      @config = config.merge("instance" => "provision")
      @progress = progress
    end

    def build(name)
      VM.check_build
      VM.check_network if Network.nic?(@config.fetch("network"))
      Instance.directory?(STATE, create: true)
      target = Snapshots.path(name, create: true)
      check_unused(target)
      # Install both explicitly so an interrupted build unwinds the guest
      # and the private directory even when the launcher resets SIGINT.
      interrupt = Signal.trap("INT") { Thread.main.raise Interrupt }
      terminate = Signal.trap("TERM") { Thread.main.raise Interrupt }
      Dir.mktmpdir(".provision-", Snapshots::DIRECTORY) do |dir|
        staged = File.join(dir, "snapshot")
        result = capture(dir, staged)
        return result unless result.fetch("code").zero?

        # Only publish a complete, restorable save after the guest exits.
        # Another writer may have claimed the name while we provisioned.
        Snapshots.verify_path(staged)
        check_unused(target)
        File.rename(staged, target)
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

    def capture(dir, staged)
      kernel = VM.prepare { |line| @progress.call("#{line}\n") }
      disk = File.join(dir, "data.ext4") if @config.fetch("persistent")
      guest = Guest.new(@config, &@progress)
      # Keep the template NIC and requested mappings in the snapshot. Only
      # the eventual fork or restore may bind those ports on the host.
      result = guest.cold_boot(kernel, disk, forwards: [])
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
