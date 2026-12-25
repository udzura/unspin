# frozen_string_literal: true

module Unspin
  # A pair of raw samples from the same guest. Keep rates in bytes per
  # second until rendering so JSON consumers never have to parse units.
  class Stats
    HEADER = ["NAME", "CPU", "MEM USED / TOTAL", "MEM %", "NET RX / TX", "BLOCK R / W", "PIDS"].freeze

    def self.parse(text)
      row = JSON.parse(text)
      unless row.is_a?(Hash) && row["version"] == 1
        raise "unsupported unspin-agent response"
      end
      %w[time_ns cpu_busy_ticks cpu_total_ticks memory_total_bytes processes].each { |key| row.fetch(key) }
      row.each do |key, value|
        raise "invalid agent counter #{key}" unless value.is_a?(Integer) && value.between?(0, (1 << 64) - 1)
      end
      row
    end

    def initialize(name, previous, current)
      @name = name
      @previous = previous
      @current = current
      @seconds = (current.fetch("time_ns") - previous.fetch("time_ns")) / 1_000_000_000.0
      raise "guest clock did not advance" unless @seconds.positive?
    end

    def report
      total = @current.fetch("memory_total_bytes")
      available = @current["memory_available_bytes"]
      used = total - available if available && available <= total
      interfaces = @current["interfaces"]
      network = interfaces && interfaces.positive? && interfaces == @previous["interfaces"]
      {
        "name" => @name,
        "interval_seconds" => @seconds,
        "cpu_percent" => percent(delta("cpu_busy_ticks"), delta("cpu_total_ticks")),
        "memory" => {"used_bytes" => used, "total_bytes" => total, "percent" => percent(used, total)},
        "network" => {
          "interfaces" => interfaces,
          "rx_bytes_per_second" => network ? rate("rx_bytes") : nil,
          "tx_bytes_per_second" => network ? rate("tx_bytes") : nil
        },
        "block_io" => {
          "read_bytes_per_second" => rate("block_read_bytes"),
          "write_bytes_per_second" => rate("block_write_bytes")
        },
        "processes" => @current.fetch("processes")
      }
    end

    def self.row(report)
      memory = report.fetch("memory")
      net = report.fetch("network")
      disk = report.fetch("block_io")
      traffic = net["interfaces"] == 0 ? "off" : rates(net, "rx", "tx")
      [report.fetch("name"), percentage(report["cpu_percent"]),
       "#{size(memory['used_bytes'])} / #{size(memory['total_bytes'])}",
       percentage(memory["percent"]), traffic, rates(disk, "read", "write"),
       report.fetch("processes").to_s]
    end

    def self.percentage(value)
      value ? format("%.1f%%", value) : "-"
    end

    def self.rates(counters, first, second)
      [first, second].map do |key|
        value = counters["#{key}_bytes_per_second"]
        value ? "#{size(value)}/s" : "-"
      end.join(" / ")
    end

    def self.size(bytes)
      return "-" unless bytes
      return "#{bytes}B" if bytes < 1024
      value = bytes.to_f
      %w[KiB MiB GiB TiB].each do |unit|
        value /= 1024
        return format("%.1f%s", value, unit) if value < 1024 || unit == "TiB"
      end
    end

    private

    def delta(key)
      before = @previous[key]
      after = @current[key]
      after - before if before && after && after >= before
    end

    def rate(key)
      bytes = delta(key)
      (bytes / @seconds).round if bytes
    end

    def percent(part, total)
      (100.0 * part / total).round(2) if part && total && total.positive? && part <= total
    end
  end
end
