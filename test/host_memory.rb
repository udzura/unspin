# frozen_string_literal: true

require "tmpdir"
require_relative "../lib/unspin/host_memory"

# Exercise both Linux paths on all development hosts, including macOS.
Dir.mktmpdir do |root|
  binary = "/bin/sh"
  add = ->(pid, parent) do
    dir = File.join(root, pid.to_s)
    Dir.mkdir(dir)
    File.symlink(binary, "#{dir}/exe")
    File.write("#{dir}/status", "PPid:\t#{parent}\nVmRSS:\t  101 kB\n")
    dir
  end
  add.call(21, Process.pid + 1)
  dir = add.call(22, Process.pid)
  File.write("#{dir}/smaps_rollup", "Rss:  100 kB\nPss_Anon: 10 kB\nPss:  75 kB\n")
  read = -> { Unspin::HostMemory.linux(binary, root) }
  expected = {pid: 22, rss_bytes: 100 * 1024, pss_bytes: 75 * 1024}
  raise "wrong VM or units" unless read.call == expected
  add.call(23, Process.pid)
  raise "ambiguous VM" unless read.call.nil?
  raise "worker hid VM" unless Unspin::HostMemory.linux(binary, root, vm_pid: 22) == expected
  raise "wrong parent" if Unspin::HostMemory.linux(binary, root, vm_pid: 21)

  FileUtils.mkdir_p("#{root}/self/task/1")
  FileUtils.mkdir_p("#{root}/self/task/2")
  File.write("#{root}/self/task/1/children", "")
  File.write("#{root}/self/task/2/children", "22 45 ")
  raise "missed child of another thread" unless read.call == expected
  File.unlink("#{dir}/smaps_rollup")
  raise "bad VmRSS fallback" unless read.call == {pid: 22, rss_bytes: 101 * 1024, pss_bytes: nil}
  File.write("#{dir}/status", "PPid:\t#{Process.pid}\nVmRSS: invalid\n")
  raise "invalid RSS" unless read.call.nil?
end
puts "Linux process selection and memory counters OK"
