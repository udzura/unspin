# frozen_string_literal: true

require_relative "../lib/unspin/memory_report"

code = {
  "mir_bytecode_bytes" => 4096, "mir_instruction_bytes" => 32, "mir_metadata_bytes" => 0,
  "jit_code_bytes" => 0, "prepared_functions" => 6, "pending_functions" => 4
}
kernel = code.merge(
  "linear_memory_bytes" => 128 << 20, "mir_cache_buffer_bytes" => 512,
  "mir_cache_entry_bytes" => 0, "wmir_mapped_bytes" => 90 << 20, "wmir_record_bytes" => 76 << 20
)
jit = code.merge(
  "enabled" => true, "linked_instances" => 3, "active_slots" => 3, "compiled" => 5,
  "failed" => 1, "freed" => 2, "mir_bytecode_bytes" => 17
)
cache = {"wasm_modules" => 2, "wasm_bytes" => 1024, "mir_files" => 1, "mir_file_bytes" => 131_072}
workers = {"active" => 1, "at_load" => [kernel], "last_exit" => kernel.merge("mir_cache_buffer_bytes" => 104)}
report = {
  "name" => "web", "kernel" => kernel, "kwemu" => jit,
  "host" => {"initrd_bytes" => 123, "root_image_bytes" => 456},
  "kwwasi" => {"cache" => cache, "workers" => workers}
}

rows = Unspin::MemoryReport.rows(report)
raise rows.inspect unless rows.include?(["Host VM", "Process memory", "unavailable"])
raise rows.inspect unless rows.include?(["Guest Linux", "Memory", "unavailable"])
raise rows.inspect unless rows.include?(["Kernel", "Linear memory", "128.0MiB"]) &&
  rows.include?(["", "WMIR mapping", "90.0MiB"]) && rows.include?(["", "  of which records", "76.0MiB"]) &&
  rows.include?(["kwemu", "Linked instances / slots", "3 / 3"]) &&
  rows.select { |row| row[1] == "MIR bytecode" }.map(&:last) == %w[4.0KiB 17B 4.0KiB 4.0KiB] &&
  rows.include?(["", "Cached Wasm modules", "2 / 1.0KiB"]) &&
  rows.include?(["", "MIR2 files on disk", "1 / 128.0KiB"]) &&
  rows.include?(["At load", "Linear memory", "128.0MiB"]) &&
  rows.include?(["Last exit", "Linear memory", "128.0MiB"]) &&
  rows.include?(["", "MIR decoder buffer", "104B"])

report["kwwasi"] = {"cache" => nil, "workers" => {"active" => 0, "at_load" => [], "last_exit" => nil}}
report["host"]["process"] = {"rss_bytes" => 2 << 20, "pss_bytes" => nil}
report["guest"] = {"total_bytes" => 8 << 20, "available_bytes" => 6 << 20, "used_bytes" => 2 << 20, "percent" => 25.0}
rows = Unspin::MemoryReport.rows(report)
raise rows.inspect unless rows.include?(["Guest Linux", "Used / total", "2.0MiB / 8.0MiB (25.0%)"]) &&
  rows.include?(["", "Available", "6.0MiB"])
raise rows.inspect unless rows.include?(["Host VM", "Proportional set (PSS)", "-"]) &&
  rows.include?(["", "Resident set (RSS)", "2.0MiB"])
raise rows.inspect unless rows.last(2) == [["kwwasi", "Active workers", "0"], ["", "Cache", "off"]]
puts "VM memory report with linked code, cached files and worker samples OK"
