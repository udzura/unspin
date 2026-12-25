# frozen_string_literal: true

require "json"
require_relative "../lib/unspin/stats"

before = {
  "version" => 1, "time_ns" => 7_000_000_000, "processes" => 4,
  "cpu_busy_ticks" => 100, "cpu_total_ticks" => 200,
  "memory_available_bytes" => 3072, "memory_total_bytes" => 4096,
  "rx_bytes" => 10, "tx_bytes" => 20, "interfaces" => 1,
  "block_read_bytes" => 0, "block_write_bytes" => 1024
}
after = before.merge("time_ns" => 9_000_000_000, "cpu_busy_ticks" => 120,
                     "cpu_total_ticks" => 300, "rx_bytes" => 50, "tx_bytes" => 20,
                     "block_read_bytes" => 4096, "block_write_bytes" => 2048)
def report(before, after)
  Unspin::Stats.new("dev", before, Unspin::Stats.parse(JSON.generate(after))).report
end

row = report(before, after)
raise row.inspect unless row == {
  "name" => "dev", "interval_seconds" => 2.0, "cpu_percent" => 20.0,
  "memory" => {"used_bytes" => 1024, "total_bytes" => 4096, "percent" => 25.0},
  "network" => {"interfaces" => 1, "rx_bytes_per_second" => 20, "tx_bytes_per_second" => 0},
  "block_io" => {"read_bytes_per_second" => 2048, "write_bytes_per_second" => 512},
  "processes" => 4
}
raise unless Unspin::Stats.row(row).include?("20B/s / 0B/s")
missing = after.merge("cpu_busy_ticks" => 20, "interfaces" => 0, "block_write_bytes" => 0)
missing.delete("memory_available_bytes")
row = report(before, missing)
raise unless row["cpu_percent"].nil? && row["memory"]["percent"].nil?
raise unless row["network"]["rx_bytes_per_second"].nil? && row["block_io"]["write_bytes_per_second"].nil?
raise unless Unspin::Stats.row(row).include?("off")
raise unless report(before, after.merge("cpu_total_ticks" => 200))["cpu_percent"].nil?
[before, after.merge("version" => 2), after.merge("processes" => "42")].each do |invalid|
  begin
    report(before, invalid)
  rescue RuntimeError
    next
  end
  raise "accepted invalid sample"
end
puts "Guest stats calculations OK"
