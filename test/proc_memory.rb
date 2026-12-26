# frozen_string_literal: true

require_relative "../lib/unspin/proc_memory"

class Guest
  Result = Struct.new(:stdout, :success?)

  def initialize(output, success = true)
    @output = output
    @success = success
  end

  def exec(*argv, user:, timeout:)
    raise "unexpected command" unless argv == ["/bin/cat", "/proc/meminfo"] && user == "user" && timeout == 5
    raise Timeout::Error if @output.nil?
    Result.new(@output, @success)
  end
end

def sample(text, success = true)
  Unspin::ProcMemory.guest(Guest.new(text, success))
end

base = "MemFree: 1024 kB\nMemTotal:  8192 kB\n"
valid = base + "MemAvailable:\t6144 kB\n"
raise "incorrect usage" unless sample(valid) == {
  "total_bytes" => 8 << 20, "available_bytes" => 6 << 20, "used_bytes" => 2 << 20, "percent" => 25.0
}
raise "zero available" unless sample(base + "MemAvailable: 0 kB\n")["percent"] == 100.0
["", "9999 kB", "-1 kB", "1024 B", "one kB"].each do |invalid|
  report = sample(base + "MemAvailable: #{invalid}\n")
  raise report.inspect unless report["total_bytes"] == 8 << 20 &&
    report.values_at("available_bytes", "used_bytes", "percent") == [nil, nil, nil]
end
raise "missing total" if sample("MemAvailable: 100 kB\n")
raise "zero total" if sample("MemTotal: 0 kB\n")
raise "command failed" if sample(valid, false)
raise "guest timed out" if sample(nil)
puts "Guest meminfo units, usage and unavailable readings OK"
