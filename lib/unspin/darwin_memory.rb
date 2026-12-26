# frozen_string_literal: true

require "fiddle/import"

module Unspin
  module DarwinMemory
    extend Fiddle::Importer
    dlload "/usr/lib/libproc.dylib"
    extern "int proc_listchildpids(int, void*, int)"
    extern "int proc_pidpath(int, void*, unsigned int)"
    extern "int proc_pid_rusage(int, int, void*)"

    def self.sample(binary, vm_pid: nil)
      children = "\0".b * 256
      count = proc_listchildpids(Process.pid, children, children.bytesize)
      return unless count.positive? && count * 4 < children.bytesize

      path = "\0".b * 4096 # PROC_PIDPATHINFO_MAXSIZE
      matches = children.unpack("i*").take(count).select do |pid|
        next false if vm_pid && pid != vm_pid
        length = proc_pidpath(pid, path, path.bytesize)
        length.positive? && File.identical?(path.byteslice(0, length), binary)
      end
      return unless matches.size == 1

      # sys/resource.h, rusage_info_v0: UUID followed by ten uint64_t
      # fields. ri_resident_size and ri_phys_footprint are fields 7 and 8.
      info = "\0".b * (16 + 10 * 8)
      pid = matches.first
      return unless proc_pid_rusage(pid, 0, info).zero?
      rss, footprint = info.unpack("@64Q2")
      {pid: pid, rss_bytes: rss, phys_footprint_bytes: footprint}
    end
  end
end
