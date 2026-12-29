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

class LaunchProbe
  attr_reader :command

  def initialize(command)
    @command = command
  end

  def exec(*)
    Wardite::Unkernel::Result.new("", "", 0, nil)
  end

  def shutdown
  end
end

original = Wardite::Unkernel.method(:boot)
begin
  Wardite::Unkernel.define_singleton_method(:boot) { |**opts| LaunchProbe.new(opts.fetch(:host_command)) }
  [false, true].each do |builder|
    guest = Unspin::Guest.new(config, builder: builder, rootfs: root) {}
    guest.cold_boot(kernel, nil)
    raise guest.vm.command.inspect unless guest.vm.command == expected
  ensure
    guest&.shutdown
  end
ensure
  Wardite::Unkernel.define_singleton_method(:boot, original)
end
puts "Normal and builder boots preserve the root disk argument OK"
