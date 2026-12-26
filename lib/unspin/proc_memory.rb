# frozen_string_literal: true

require "timeout"

module Unspin
  module ProcMemory
    # Linux reports KiB with the suffix "kB" in both meminfo and smaps.
    def self.bytes(text, key)
      kib = text[/^#{key}:[ \t]+(\d+)[ \t]+kB[ \t]*$/, 1]
      kib.to_i * 1024 if kib
    end

    # Share the guest calculation with stats, which receives bytes from
    # unspin-agent. MemFree cannot substitute for MemAvailable.
    def self.usage(total, available)
      used = total - available if available && available.between?(0, total)
      percent = (100.0 * used / total).round(2) if used && total.positive?
      {"used_bytes" => used, "total_bytes" => total, "percent" => percent}
    end

    def self.guest(vm)
      result = vm.exec("/bin/cat", "/proc/meminfo", user: "user", timeout: 5)
      return unless result.success?
      total = bytes(result.stdout, "MemTotal")
      return unless total&.positive?
      available = bytes(result.stdout, "MemAvailable")
      available = nil if available && available > total
      usage(total, available).merge("available_bytes" => available)
    rescue Timeout::Error, IOError, SystemCallError
      # Keep reporting host and runtime counters if kwtty is unavailable.
      nil
    end
  end
end
