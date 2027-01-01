# frozen_string_literal: true

require "timeout"
require_relative "../../vendor/wardite-unkernel/lib/wardite/unkernel"

require_relative "snapshots"
require_relative "debian"
require_relative "ports"
require_relative "agent"
require_relative "host_memory"

module Unspin
  # One VM and its serial transport, independent of the instance registry,
  # daemon control socket and destination of any snapshots.
  class Guest
    attr_reader :vm, :serial, :pending, :agent, :vm_pid, :rootfs

    def initialize(config, builder: false, rootfs: nil, &progress)
      @debian = config.fetch("image") == Debian::NAME
      @rootfs = rootfs || (@debian ? Debian::DISK : VM::ALPINE)
      @builder = builder
      @config = config
      @progress = progress
      @agent = Agent.new
    end

    def prepare
      Debian.verify_disk!(@rootfs) if @debian
      VM.prepare(kernel: @config.fetch("kernel"), rootfs: @rootfs) { |line| @progress.call("#{line}\n") }
    end

    def cold_boot(kernel, disk, log: nil, forwards: @config.fetch("forwards"))
      # Defer a foreground build's cancellation until we own the session
      # and can shut it down. Provisioners remain interruptible.
      Thread.handle_interrupt(Interrupt => :never) { boot(kernel, disk, forwards: forwards) }
      verify_smp_cpus! if @config.fetch("kernel") == "smp"
      name = @config.fetch("name")
      @progress.call("Setting hostname to #{name}\n")
      hostname = @vm.exec("hostname", name, user: "0")
      raise "setting hostname: #{hostname.stderr}" unless hostname.success?
      Guest.provision(@vm, @config.fetch("scripts"), log: log, &@progress)
    end

    def restore(kernel, disk, path)
      Snapshots.check_kernel!(@config.fetch("kernel"))
      boot(kernel, disk, restore: path)
      state = Wardite::Unkernel::Snapshot.new(path)
      @pending = state.metadata.fetch("console").unpack1("m0")
      @agent = Agent.new(state.metadata["agent"])
    end

    def snapshot(path)
      metadata = Snapshots.metadata(@config, @pending)
      metadata["agent"] = @agent.snapshot
      @vm.snapshot(path, metadata: metadata, resume_network: !@builder)
    end

    def shutdown
      vm = @vm
      @vm = nil
      vm.shutdown if vm
    ensure
      @serial&.close
    end

    def read_serial
      data = @serial.readpartial(16_384)
      previous = @pending.bytesize
      @pending << data
      yield data, @pending, previous if block_given?
      data
    ensure
      @pending = @pending.byteslice(-4096, 4096) if @pending.bytesize > 4096
    end

    def self.provision(vm, scripts, log: nil)
      out = "".b
      err = "".b
      scripts.each_with_index do |script, index|
        yield("Running provisioner #{index + 1}/#{scripts.size}\n") if block_given?
        timeout = script.fetch("timeout", Config::DEFAULT_PROVISION_TIMEOUT)
        begin
          step = vm.exec("/bin/sh", "-eu", "-s", stdin: script.fetch("script"),
                         user: script.fetch("user"), timeout: timeout)
        rescue Timeout::Error
          failure = "Provisioner #{index + 1} timed out after #{timeout}s. Increase the timeout on vm.provision.\n"
          log&.write(failure)
          err << failure
          return {"code" => 124, "stdout" => out, "stderr" => err}
        end
        out << step.stdout
        err << step.stderr
        unless step.success?
          failure = "Provisioner #{index + 1} failed.\n"
          log&.write(failure)
          err << failure
          return {"code" => step.exitstatus || 128 + step.termsig, "stdout" => out, "stderr" => err}
        end
      end
      {"code" => 0, "stdout" => out, "stderr" => err}
    end

    private

    def verify_smp_cpus!
      path = "/sys/devices/system/cpu/online"
      result = @vm.exec("cat", path, user: "0", timeout: 20)
      raise "SMP CPU check failed reading #{path}: #{result.stderr.strip}" unless result.success?
      online = result.stdout.chomp
      raise "SMP requires online CPUs 0-1, got #{online.inspect}" unless online == "0-1"
    rescue Timeout::Error, IOError => error
      raise "SMP CPU check failed reading #{path}: #{error.message}"
    end

    def boot(kernel, disk, restore: nil, forwards: @config.fetch("forwards"))
      phase = @builder && !restore ? "setup" : "runtime"
      network = VM.network_options(@config, phase: phase)
      profile = @debian ? {guest: "distro", root_check: Debian.method(:check_root)} : {}
      @serial, slave = UNIXSocket.pair
      @pending = "".b
      # Unkernel.boot waits for the first prompt. Drain the serial port as it
      # boots, then hand it to the normal console loop before sending results.
      finished, signal = IO.pipe
      reader = Thread.new do
        loop do
          ready = IO.select([@serial, finished]).first
          break unless ready.include?(@serial)
          @progress.call(read_serial)
        end
      rescue EOFError
        # A boot failure closes the serial port.
      end
      begin
        @config["ports"] = Ports.bind(forwards) do |ports|
          @vm = Wardite::Unkernel.boot(
            host_command: VM.host_command(kernel, @config.fetch("instance"),
                                          kernel: @config.fetch("kernel"), rootfs: @rootfs),
            kwemu_jit: @config.fetch("kwemu_jit"),
            wasi: @config.fetch("wasi"), wasi_cache: @config.fetch("wasi_cache"),
            wasi_command: @config["wasi"] ? [VM::BINARY, "--wasi-worker"] : nil,
            idle_gc: @config.fetch("idle_gc"),
            data: disk, restore: restore,
            share: @config["share"], share_target: @config["share_target"],
            **profile, **network, forwards: ports,
            console_io: slave, log: $stderr, timeout: 180
          )
        end
      ensure
        signal.close
        slave.close
        reader.value
        finished.close
      end
      # Workers run the same executable. Identify the VM before provisioners
      # or clients can start a WASI command and keep checking its identity.
      @vm_pid = HostMemory.sample(VM::BINARY)&.fetch(:pid) if @config["wasi"]
    end
  end
end
