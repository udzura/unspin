# frozen_string_literal: true

require_relative "stats"

module Unspin
  # Keep mappings, serialized files, runtime buffers and historical samples
  # separate. Summing them would double-count some data and miss other costs.
  module MemoryReport
    def self.rows(report)
      kernel = report.fetch("kernel")
      host = report.fetch("host")
      jit = report.fetch("kwemu")
      rows = [["VM #{report.fetch('name')}", "METRIC", "VALUE"]]
      process_rows(rows, host["process"])
      guest_rows(rows, report["guest"])
      rows << ["Kernel", "Linear memory", Stats.size(kernel.fetch("linear_memory_bytes"))]
      code_rows(rows, kernel)
      rows << ["", "MIR decoder buffer", Stats.size(kernel.fetch("mir_cache_buffer_bytes"))]
      rows << ["", "MIR2 file", Stats.size(kernel.fetch("mir_cache_entry_bytes"))]
      rows << ["", "WMIR mapping", Stats.size(kernel.fetch("wmir_mapped_bytes"))]
      rows << ["", "  of which records", Stats.size(kernel.fetch("wmir_record_bytes"))]
      rows << ["Images", "Initramfs", Stats.size(host.fetch("initrd_bytes"))]
      rows << ["", "Root image", Stats.size(host.fetch("root_image_bytes"))]

      if jit.fetch("enabled")
        rows << ["kwemu", "Linked instances / slots", "#{jit.fetch('linked_instances')} / #{jit.fetch('active_slots')}"]
        rows << ["", "Compiled / failed / freed", %w[compiled failed freed].map { |key| jit.fetch(key) }.join(" / ")]
        code_rows(rows, jit)
      else
        rows << ["kwemu", "JIT", "off"]
      end
      wasi_rows(rows, report.fetch("kwwasi"))
      rows
    end

    def self.process_rows(rows, process)
      return rows << ["Host VM", "Process memory", "unavailable"] unless process

      if process.key?("phys_footprint_bytes")
        rows << ["Host VM", "Physical footprint", Stats.size(process["phys_footprint_bytes"])]
      else
        rows << ["Host VM", "Proportional set (PSS)", Stats.size(process["pss_bytes"])]
      end
      rows << ["", "Resident set (RSS)", Stats.size(process.fetch("rss_bytes"))]
    end

    def self.guest_rows(rows, guest)
      return rows << ["Guest Linux", "Memory", "unavailable"] unless guest

      used = Stats.size(guest["used_bytes"])
      total = Stats.size(guest.fetch("total_bytes"))
      usage = "#{used} / #{total}"
      usage += " (#{Stats.percentage(guest['percent'])})" if guest["percent"]
      rows << ["Guest Linux", "Used / total", usage]
      rows << ["", "Available", Stats.size(guest["available_bytes"])]
    end

    def self.code_rows(rows, runtime)
      rows << ["", "MIR bytecode", Stats.size(runtime.fetch("mir_bytecode_bytes"))]
      rows << ["", "MIR instructions", Stats.size(runtime.fetch("mir_instruction_bytes"))]
      rows << ["", "MIR metadata", Stats.size(runtime.fetch("mir_metadata_bytes"))]
      rows << ["", "Native JIT code", Stats.size(runtime.fetch("jit_code_bytes"))]
      rows << ["", "Functions ready / pending", "#{runtime.fetch('prepared_functions')} / #{runtime.fetch('pending_functions')}"]
    end

    def self.wasi_rows(rows, service)
      return rows << ["kwwasi", "Service", "off"] unless service

      workers = service.fetch("workers")
      rows << ["kwwasi", "Active workers", workers.fetch("active").to_s]
      if (cache = service.fetch("cache"))
        rows << ["", "Cached Wasm modules", "#{cache.fetch('wasm_modules')} / #{Stats.size(cache.fetch('wasm_bytes'))}"]
        rows << ["", "MIR2 files on disk", "#{cache.fetch('mir_files')} / #{Stats.size(cache.fetch('mir_file_bytes'))}"]
      else
        rows << ["", "Cache", "off"]
      end
      workers.fetch("at_load").each { |sample| worker_rows(rows, "At load", sample) }
      worker_rows(rows, "Last exit", workers["last_exit"]) if workers["last_exit"]
    end

    def self.worker_rows(rows, label, sample)
      rows << [label, "Linear memory", Stats.size(sample.fetch("linear_memory_bytes"))]
      rows << ["", "MIR bytecode", Stats.size(sample.fetch("mir_bytecode_bytes"))]
      rows << ["", "MIR decoder buffer", Stats.size(sample.fetch("mir_cache_buffer_bytes"))]
    end
  end
end
