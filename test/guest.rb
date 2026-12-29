# frozen_string_literal: true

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

  def exec(*argv, stdin:, user:)
    raise argv.inspect unless argv == ["/bin/sh", "-eu", "-s"]
    @calls << [stdin, user]
    Wardite::Unkernel::Result.new(@calls.size.to_s, "", @calls.size == 2 ? 7 : 0, nil)
  end
end

scripts = [{"script" => "first", "user" => "0"}, {"script" => "second", "user" => ""},
           {"script" => "skipped", "user" => "0"}]
log = StringIO.new
vm = ProvisionProbe.new
reply = Unspin::Guest.provision(vm, scripts, log: log) { |line| log.write(line) }
raise vm.calls.inspect unless vm.calls == [["first", "0"], ["second", ""]]
raise reply.inspect unless reply == {"code" => 7, "stdout" => "12", "stderr" => "Provisioner 2 failed.\n"}
raise log.string unless log.string == "Running provisioner 1/3\nRunning provisioner 2/3\nProvisioner 2 failed.\n"
raise "replay differs" unless Unspin::Guest.provision(ProvisionProbe.new, scripts) == reply
puts "Provision order, user selection and failure reporting OK"
