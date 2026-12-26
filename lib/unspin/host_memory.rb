# frozen_string_literal: true

require_relative "proc_memory"

module Unspin
  # Each instance has its own controller. Only measure a unique, direct
  # child running the VM executable. Never select a PID by its name alone.
  module HostMemory
    def self.sample(binary, vm_pid: nil)
      case RUBY_PLATFORM
      when /darwin/
        require_relative "darwin_memory"
        DarwinMemory.sample(binary, vm_pid: vm_pid)
      when /linux/
        linux(binary, vm_pid: vm_pid)
      end
    rescue SystemCallError, IOError, LoadError
      nil
    end

    def self.linux(binary, root = "/proc", vm_pid: nil)
      children = Dir.glob("#{root}/self/task/*/children")
      pids = if children.empty?
        # Kernels built without CONFIG_PROC_CHILDREN omit the children files.
        Dir.children(root).grep(/\A[1-9]\d*\z/)
      else
        children.flat_map do |path|
          File.read(path).split
        rescue Errno::ENOENT
          [] # A controller thread exited during enumeration.
        end.uniq
      end
      matches = pids.select do |pid|
        next false if vm_pid && pid.to_i != vm_pid
        File.identical?("#{root}/#{pid}/exe", binary) &&
          File.read("#{root}/#{pid}/status")[/^PPid:\s+(\d+)$/, 1] == Process.pid.to_s
      end
      return unless matches.size == 1

      pid = matches.first
      dir = "#{root}/#{pid}"
      rollup = begin
        File.read("#{dir}/smaps_rollup")
      rescue SystemCallError
        "" # Restricted or unavailable. VmRSS is a less precise fallback.
      end
      status = File.read("#{dir}/status")
      return unless status[/^PPid:\s+(\d+)$/, 1] == Process.pid.to_s
      rss = ProcMemory.bytes(rollup, "Rss") || ProcMemory.bytes(status, "VmRSS")
      return unless rss
      {pid: pid.to_i, rss_bytes: rss, pss_bytes: ProcMemory.bytes(rollup, "Pss")}
    end
  end
end
