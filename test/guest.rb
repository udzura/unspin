# frozen_string_literal: true

require "socket"
require "stringio"
require_relative "../lib/unspin/cli"
require_relative "../lib/unspin/guest"

# A provisioning error must stop both a cold boot and a later replay at
# the same step. The server only supplies a boot log on the initial run.
class ProvisionProbe
  attr_reader :calls

  def initialize
    @calls = []
  end

  def exec(*argv, stdin:, user:, timeout:)
    raise argv.inspect unless argv == ["/bin/sh", "-eu", "-s"]
    @calls << [stdin, user, timeout]
    raise Timeout::Error, "guest command timed out" if stdin == "slow"
    Wardite::Unkernel::Result.new(@calls.size.to_s, "", @calls.size == 2 ? 7 : 0, nil)
  end
end

config = Unspin::Config.new
[nil, true, false, 0, -1, 1.5, "600"].each do |value|
  config.provision :shell, inline: "invalid", timeout: value
  raise "accepted timeout #{value.inspect}"
rescue ArgumentError => error
  raise unless error.message.include?("timeout")
end
config.provision :shell, inline: "first"
config.provision :shell, path: __FILE__, privileged: false, timeout: 1200
config.provision :shell, inline: "skipped"
scripts = config.settings.fetch("scripts")
log = StringIO.new
vm = ProvisionProbe.new
reply = Unspin::Guest.provision(vm, scripts, log: log) { |line| log.write(line) }
raise vm.calls.inspect unless vm.calls == [["first", "0", 600], [File.read(__FILE__), "", 1200]]
raise reply.inspect unless reply == {"code" => 7, "stdout" => "12", "stderr" => "Provisioner 2 failed.\n"}
raise log.string unless log.string == "Running provisioner 1/3\nRunning provisioner 2/3\nProvisioner 2 failed.\n"
raise "replay differs" unless Unspin::Guest.provision(ProvisionProbe.new, scripts) == reply

scripts[1] = {"script" => "slow", "user" => "", "timeout" => 2}
log = StringIO.new
vm = ProvisionProbe.new
reply = Unspin::Guest.provision(vm, scripts, log: log)
raise vm.calls.inspect unless vm.calls == [["first", "0", 600], ["slow", "", 2]]
raise reply.inspect unless reply["code"] == 124 && reply["stdout"] == "1" &&
  reply["stderr"].include?("Provisioner 2 timed out after 2s") && log.string == reply["stderr"]
raise "timeout replay differs" unless Unspin::Guest.provision(ProvisionProbe.new, scripts) == reply
puts "Provision order, timeouts, user selection and failure reporting OK"

# Exercise the launch boundary without starting a VM. Keep the real platform
# prefix (including the optional macOS display name) in both comparisons.
kernel = "/cache/unkernel.wmir"
root = "/images/custom root.erofs"
config = Unspin::Config.new.settings.merge("instance" => "probe")
standard = Unspin::VM.host_command(kernel, "probe")
raise standard.inspect unless standard.last(2) == [kernel, Unspin::VM::ALPINE]
expected = standard[0...-1] + [root]
raise unless Unspin::VM.host_command(kernel, "probe", rootfs: root) == expected
raise unless Unspin::VM.host_command(kernel, "probe", kernel: "ebpf") == standard
smp = Unspin::VM.host_command(kernel, "probe", kernel: "smp")
raise smp.inspect unless smp == standard.dup.insert(1, "--smp")

class LaunchProbe
  ONLINE = ["cat", "/sys/devices/system/cpu/online"].freeze
  attr_reader :command, :calls

  def initialize(command, online: Wardite::Unkernel::Result.new("0-1\n", "", 0, nil))
    @command = command
    @online = online
    @calls = []
  end

  def exec(*argv, **)
    @calls << argv
    return @online if argv == ONLINE
    Wardite::Unkernel::Result.new("", "", 0, nil)
  end

  def shutdown
  end
end

original = Wardite::Unkernel.method(:boot)
prepare = Unspin::VM.method(:prepare)
begin
  Wardite::Unkernel.define_singleton_method(:boot) { |**opts| LaunchProbe.new(opts.fetch(:host_command)) }
  Unspin::VM.define_singleton_method(:prepare) { |kernel:, rootfs:| [kernel, rootfs] }
  [["default", false], ["default", true], ["ebpf", false], ["ebpf", true], ["smp", false]].each do |profile, builder|
    guest = Unspin::Guest.new(config.merge("kernel" => profile), builder: builder, rootfs: root) {}
    raise "prepared a different kernel or disk" unless guest.prepare == [profile, root]
    guest.cold_boot(kernel, nil)
    expected = Unspin::VM.host_command(kernel, "probe", rootfs: root, kernel: profile)
    raise guest.vm.command.inspect unless guest.vm.command == expected
    calls = [["hostname", config.fetch("name")]]
    calls.unshift(LaunchProbe::ONLINE) if profile == "smp"
    raise guest.vm.calls.inspect unless guest.vm.calls == calls
  ensure
    guest&.shutdown
  end

  # An unsuccessful read must fail even if the command printed the expected range.
  [["0\n", "", 0, /online CPUs 0-1, got "0"/],
   ["0-2\n", "", 0, /online CPUs 0-1, got "0-2"/],
   ["0-1\n", "read error", 1, /SMP CPU check failed.*read error/]].each do |out, err, code, failure|
    online = Wardite::Unkernel::Result.new(out, err, code, nil)
    Wardite::Unkernel.define_singleton_method(:boot) do |**opts|
      LaunchProbe.new(opts.fetch(:host_command), online: online)
    end
    guest = Unspin::Guest.new(config.merge("kernel" => "smp", "scripts" => scripts)) {}
    guest.cold_boot(kernel, nil)
    raise "accepted invalid SMP CPU state"
  rescue RuntimeError => error
    raise unless failure.match?(error.message)
    raise guest.vm.calls.inspect unless guest.vm.calls == [LaunchProbe::ONLINE]
  ensure
    guest&.shutdown
  end
ensure
  Wardite::Unkernel.define_singleton_method(:boot, original)
  Unspin::VM.define_singleton_method(:prepare, prepare)
end
puts "Normal and builder boots preserve the kernel profile and root disk OK"
puts "SMP verifies both online CPUs before hostname and provisioning OK"

class RootProbe
  def initialize(report, uid = "1000")
    @report = report
    @uid = uid
  end

  def exec(*args, **options)
    output = args == ["id", "-u"] ? "#{@uid}\n" : @report
    Wardite::Unkernel::Result.new(output, "", 0, nil)
  end
end

debian = Unspin::Debian
report = <<~TEXT
  name=#{debian::DISTRO}
  image=#{debian::IMAGE}
  upper=tmpfs
  why=no data disk
  dev=/dev/wda
  fstype=erofs
  /dev/wda /run/kw-lower/kw/distro erofs ro,relatime 0 0
  overlay / overlay rw,relatime,lowerdir=/kw/layer:/kw/distro,upperdir=/kw/tmp/upper 0 0
  /run/kw-lower/bin/busybox
TEXT
raise "rejected expected root" unless debian.check_root(RootProbe.new(report))
["name=", "image=", "upper=tmpfs", "fstype=erofs", "erofs ro,", "overlay /", "lowerdir=", "busybox"].each do |part|
  begin
    debian.check_root(RootProbe.new(report.sub(part, "wrong")))
    raise "missed #{part}"
  rescue RuntimeError => e
    raise unless e.message.include?("why=no data disk")
  end
end
begin
  debian.check_root(RootProbe.new(report, "0"))
  raise "accepted root login"
rescue RuntimeError => e
  raise unless e.message.include?("UID 1000")
end

begin
  [false, true].each do |builder|
    progress = []
    checked = false
    Wardite::Unkernel.define_singleton_method(:boot) do |**opts|
      raise unless opts.fetch(:guest) == "distro" && opts.fetch(:host_command).last == debian::DISK
      checked = true
      opts.fetch(:root_check).call(RootProbe.new("upper=none\nwhy=rescue\n"))
    end
    guest = Unspin::Guest.new(config.merge("image" => debian::NAME, "persistent" => false,
                                           "scripts" => scripts), builder: builder) { |line| progress << line }
    guest.cold_boot(kernel, nil)
    raise "accepted rescue shell"
  rescue RuntimeError => e
    raise unless checked && e.message.include?("why=rescue") && progress.empty?
  ensure
    guest&.shutdown
  end
ensure
  Wardite::Unkernel.define_singleton_method(:boot, original)
end
puts "Debian identity, mounts and UID checked before hostname and provision OK"

def debian_config
  config = Unspin::Config.new
  config.image = Unspin::Debian::NAME
  config.persistent = false
  config
end

{
  "default kernel" => ->(c) { c.kernel = :ebpf },
  "persistent = false" => ->(c) { c.persistent = true },
  "network :disabled" => ->(c) { c.network :enabled },
  "shared directories" => ->(c) { c.share(".") },
  "WASI" => ->(c) { c.wasi = true }
}.each do |message, change|
  config = debian_config
  change.call(config)
  begin
    config.settings
    raise "accepted unsupported feature #{message}"
  rescue ArgumentError => e
    raise unless e.message.include?(message)
  end
end
saved = Unspin::Snapshots.settings(debian_config.settings)
raise saved.inspect unless saved["images"].keys.sort == %w[debian-trixie-slim-arm64.erofs distro.cpio unkernel.wasm]
raise "changed Alpine snapshot" unless Unspin::Snapshots.settings(Unspin::Config.new.settings)["images"] == Unspin::Images::SHA256
puts "Debian capability limits and per-image snapshot inputs OK"
