# frozen_string_literal: true

require "tmpdir"
require "socket"
require "json"
require_relative "../lib/unspin/cli"
require_relative "../lib/unspin/server"

def rejects(pattern)
  yield
  raise "accepted invalid configuration"
rescue ArgumentError, RuntimeError => error
  raise unless pattern.match?(error.message)
end

# Stop at the launch boundary. Exercise the real template and instance lookup
# without starting a daemon, preparing a kernel or touching an existing VM.
class KernelCLI < Unspin::CLI
  def start(quiet, restart: false, config: instance_config, restore: nil)
    config
  end

  def client(command, args)
    exec_options(args, sudo: command == "sudo")
  end
end

def launch(*args)
  KernelCLI.new.run(args)
end

ENV.delete("UNSPIN_VM")
prepare = Unspin::VM.method(:prepare)
begin
  Unspin::VM.define_singleton_method(:prepare) { |kernel:| throw :prepared, kernel }
  raise unless catch(:prepared) { launch("prepare") } == "default"
  %w[default smp ebpf].each do |kernel|
    raise unless catch(:prepared) { launch("prepare", "--kernel", kernel) } == kernel
  end
ensure
  Unspin::VM.define_singleton_method(:prepare, prepare)
end
%w[up restart prepare].each do |command|
  rejects(/kernel/) { launch(command, "--kernel") }
  rejects(/kernel/) { launch(command, "--kernel", "other") }
  rejects(/duplicate --kernel/) { launch(command, "--kernel", "smp", "--kernel", "ebpf") }
end
%w[exec sudo].each do |command|
  argv = %w[echo --kernel other --kernel smp]
  raise "changed guest arguments" unless launch(command, "--target", "web", "--", *argv)["argv"] == argv
end
config = Unspin::Config.new
raise unless config.settings.fetch("kernel") == "default"
[true, false, nil, 2, :other, "SMP", ""].each do |bad|
  config.kernel = bad
  rejects(/kernel/) { config.settings }
end
config.kernel = :smp
config.kwemu_jit = true
rejects(/kwemu_jit/) { config.settings }
raise unless config.settings(kernel: "ebpf").fetch("kernel") == "ebpf"

Dir.mktmpdir("unspin-kernels") do |dir|
  Dir.chdir(dir) do
    File.write("Unfile", <<~'RUBY')
      Unspin.configure do |c|
        c.vm.template(:web) { |vm| vm.kernel = :smp }
        c.vm.template(:trace) { |vm| vm.kernel = "ebpf" }
        c.vm.template(:jit) { |vm| vm.kwemu_jit = true }
      end
    RUBY
    raise unless launch("up", "--template", "web")["kernel"] == "smp"
    raise unless launch("up", "--template", "trace")["kernel"] == "ebpf"
    rejects(/kwemu_jit/) { launch("up", "--kernel", "smp", "--template", "jit") }
    rejects(/fast-provision/) { launch("up", "--template", "web", "--fast-provision") }
    rejects(/fast-provision/) { launch("up", "--fast-provision", "--kernel", "smp") }
    rejects(/smp/) { launch("provision", "--snapshot", "bad", "--template", "web") }
    raise "created state for invalid options" if File.exist?(".unspin")

    # Exercise the actual restart path, stopping before it could halt a target.
    cli = Unspin::CLI.new
    def cli.with_stopped_vm
      raise "halt before checking kernel"
    end
    build = Unspin::VM.method(:check_build)
    check = Unspin::VM.method(:check_kernel)
    begin
      Unspin::VM.define_singleton_method(:check_build) {}
      Unspin::VM.define_singleton_method(:check_kernel) { |kernel| raise "missing #{kernel}" }
      rejects(/missing ebpf/) { cli.run(%w[restart --kernel ebpf]) }
      raise "created state before checking kernel" if File.exist?(".unspin")
    ensure
      Unspin::VM.define_singleton_method(:check_build, build)
      Unspin::VM.define_singleton_method(:check_kernel, check)
    end

    instance = Unspin::Instance.new("worker")
    instance.directory?(create: true)
    selected = launch("up", "--quiet", "--kernel", "ebpf", "--name", "worker", "--template", "web")
    instance.record(selected.merge("ports" => []))
    raise unless Unspin::Instance.list.first.fetch("kernel") == "ebpf"
    raise unless launch("restart", "--target", "worker").fetch("kernel") == "ebpf"
    raise unless launch("up", "--name", "worker").fetch("kernel") == "ebpf"
    begin
      Unspin::VM.define_singleton_method(:check_build) {}
      Unspin::VM.define_singleton_method(:prepare) do |kernel:, rootfs:|
        raise "wrong replacement disk" unless rootfs == Unspin::VM::ALPINE
        raise "offline #{kernel}"
      end
      rejects(/offline smp/) { cli.run(%w[restart --target worker --kernel smp]) }
      raise "replaced previous kernel" unless instance.metadata.fetch("kernel") == "ebpf"
    ensure
      Unspin::VM.define_singleton_method(:check_build, build)
      Unspin::VM.define_singleton_method(:prepare, prepare)
    end
    # A mismatching up must not silently report the existing guest as ready.
    def cli.request(*)
      raise "unexpected control request"
    end
    server_socket = UNIXServer.new(instance.socket)
    begin
      rejects(/restart.*--kernel default/) { cli.run(%w[up --name worker --kernel default]) }
      rejects(/restart.*--kernel default/) { cli.run(%w[up --fast-provision --name worker --kernel default]) }
    ensure
      server_socket.close
      File.unlink(instance.socket)
    end
    smp = launch("restart", "--kernel", "smp", "--target", "worker", "--quiet")
    raise unless smp.fetch("kernel") == "smp"
    instance.record(smp.merge("ports" => []))
    rejects(/smp/) { launch("snapshot", "save", "--target", "worker") }
    rejects(/smp/) { launch("restore", "save", "--target", "worker") }
    server = Unspin::Server.new
    server.instance_variable_set(:@config, smp)
    UNIXSocket.pair do |client, peer|
      client.puts(JSON.generate("command" => "snapshot", "name" => "bad"))
      server.send(:handle, peer)
      response = JSON.parse(client.gets)
      raise response.inspect unless response["code"] == 1 && response["stderr"].unpack1("m0").include?("smp")
    end
    raise "created snapshot store" if File.exist?(Unspin::Snapshots::DIRECTORY)

    # Use a real snapshot manifest and checksums with stand-in RAM.
    source = selected.merge("instance" => "worker", "persistent" => false)
    metadata = Unspin::Snapshots.metadata(source, "")
    raise unless metadata["settings"]["images"] == Unspin::Images.for_kernel("ebpf")
    devices = {"guest" => "alpine", "data" => false, "net" => "false"}
    save = lambda do |name|
      path = Unspin::Snapshots.path(name, create: true)
      Wardite::Unkernel::Snapshot.create(path, devices, metadata) { |memory, _, _| memory.write("ram") }
    end
    save.call("trace")
    raise unless Unspin::Snapshots.describe("trace")["kernel"] == "ebpf"
    raise unless launch("restore", "trace", "--target", "fresh")["kernel"] == "ebpf"
    forked = launch("fork", "trace", "--name", "copy")
    instance.record(forked.merge("ports" => []))
    File.write("Unfile", 'raise "detached boot evaluated the Unfile"')
    raise unless launch("restart", "--target", "worker")["kernel"] == "ebpf"
    Unspin::Fork.new(source, []).create("standalone")
    Dir.chdir("standalone") { raise unless Unspin.read_config.fetch("kernel") == "ebpf" }

    metadata["settings"].delete("kernel")
    save.call("mismatch")
    rejects(/settings or images/) { launch("fork", "mismatch", "--name", "new") }
    metadata["settings"]["images"] = Unspin::Images::SHA256
    save.call("legacy")
    rejects(/different kernel/) { launch("restore", "legacy", "--target", "worker") }
    raise unless launch("fork", "legacy", "--name", "old")["kernel"] == "default"
    legacy = instance.metadata
    legacy.delete("kernel")
    legacy["boot"].delete("kernel")
    legacy["boot"]["images"] = Unspin::Images::SHA256
    File.write(instance.manifest, JSON.generate(legacy))
    raise unless launch("restart", "--target", "worker")["kernel"] == "default"
    metadata["settings"]["kernel"] = "smp"
    save.call("unsupported")
    rejects(/smp/) { launch("fork", "unsupported", "--name", "new") }
  end
end
puts "Kernel selection, CLI overrides, SMP exclusions, snapshot identity and fork compatibility OK"
