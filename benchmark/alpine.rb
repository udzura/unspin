# frozen_string_literal: true

# Run with CRuby on macOS. Each argument is an unspin checkout after ./script/setup.
require "digest"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

class AlpineBenchmark
  def initialize(root, execs)
    @execs = execs
    # Compare against earlier releases that kept both scripts at the root.
    legacy = File.file?(File.join(root, "setup"))
    @cli = File.join(root, legacy ? "unspin" : "exe/unspin")
    setup = legacy ? "./setup" : "./script/setup"
    @example = File.join(root, "examples/alpine/Unfile")
    vm = File.join(root, "build/bin/unspin-vm")
    raise "Run #{setup} in #{root}" unless File.executable?(vm)
    lock = File.read(File.join(root, "spin.lock"))[/^\[lock\.wardite\]\n[^\[]+/]
    raise "No Wardite entry in #{root}/spin.lock" unless lock
    version = lock[/^version = "([^"]+)"/, 1]
    revision = lock[/^ref = "([0-9a-f]{40})"/, 1]
    stamp = File.join(root, "vendor/packages/wardite-#{version}/.spin-sha")
    raise "Run #{setup} in #{root}" unless revision && File.file?(stamp) && File.read(stamp).strip == revision
    @info = {
      wardite: revision,
      binary_bytes: File.size(vm),
      mir_workers: Integer(ENV.fetch("WARDITE_MIR_WORKERS"))
    }
  end

  def capture(*command)
    out, err, status = Open3.capture3(*command)
    raise "#{command.inspect} failed (#{status.exitstatus}): #{err}" unless status.success?
    out
  end

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def measure(result, name, *args)
    start = now
    output = capture(@cli, *args)
    result[name] = ((now - start) * 1000).round(3)
    output
  end

  # Select only the VM owned by this temporary project's server.
  def vm_pid
    owner = capture("lsof", "-t", "--", ".unspin/lock").strip
    raise "ambiguous server PID" unless owner.match?(/\A\d+\z/)
    pid = capture("pgrep", "-P", owner, "-x", "unspin-vm").strip
    raise "ambiguous VM PID" unless pid.match?(/\A\d+\z/)
    pid
  end

  def memory(pid)
    stats = capture("footprint", "-p", pid)
    %w[phys_footprint phys_footprint_peak].map do |key|
      match = stats.match(/^\s*#{key}:\s+([\d.]+)\s+(KB|MB|GB)\b/) or raise "missing #{key}"
      Float(match[1]) * {"KB" => 1.0 / 1024, "MB" => 1, "GB" => 1024}.fetch(match[2])
    end
  end

  def cpu_seconds(pid)
    capture("ps", "-p", pid, "-o", "time=").strip.split(":").reduce(0.0) { |t, v| t * 60 + Float(v) }
  end

  def exec_samples(result, pid)
    samples = {}
    samples[0] = memory(pid).first if @execs >= 10
    result[:true_ms] = Array.new(@execs) do |i|
      start = now
      capture(@cli, "exec", "true")
      elapsed = ((now - start) * 1000).round(3)
      samples[i + 1] = memory(pid).first if (i + 1) % 10 == 0
      elapsed
    end
    result[:exec_mib] = samples unless samples.empty?
  end

  def run(round)
    result = @info.merge(round: round)
    Dir.mktmpdir("unspin-bench-") do |dir|
      Dir.chdir(dir) do
        FileUtils.cp(@example, "Unfile")
        begin
          measure(result, :up_ms, "up", "--quiet")
          pid = vm_pid
          result[:ready_mib], result[:boot_peak_mib] = memory(pid)
          trace = File.read(".unspin/host.log")
          # Automatic preparation and the VM both write to the host log.
          # Count only the VM's load here, keeping preparation in up_ms.
          loads = trace.scan(/load_from_buffer: ([\d.]+)/).flatten
          result[:load_ms] = (Float(loads.fetch(-1)) * 1000).round(3)
          if trace.include?("WMIR mapped:")
            result[:kernel] = "wmir"
            result[:prepared_on_up] = loads.size > 1
          else
            result[:kernel] = "wasm"
            result[:translate_ms] = (Float(trace[/semantic MIR translation: ([\d.]+)/, 1]) * 1000).round(3)
          end
          cpu = cpu_seconds(pid)
          before = now
          sleep 2
          result[:idle_cpu_pct] = ((cpu_seconds(pid) - cpu) * 100 / (now - before)).round(2)
          raise "wrong status" unless measure(result, :status_ms, "status").include?("running: alpine-demo")
          measure(result, :repeat_up_ms, "up", "--quiet")
          raise "wrong hostname" unless capture(@cli, "exec", "hostname").strip == "alpine-demo"
          raise "wrong provisioned file" unless capture(@cli, "exec", "cat", "/home/user/welcome.txt") == "Hello from vsock!\n"
          result[:alpine] = capture(@cli, "exec", "cat", "/etc/alpine-release").strip
          result[:guest_kib] = Integer(capture(@cli, "exec", "cat", "/proc/meminfo")[/^MemTotal:\s+(\d+)/, 1])
          exec_samples(result, pid)
          path = "/home/user/bench.bin"
          measure(result, :write_sync_ms, "exec", "sh", "-c",
            "dd if=/dev/zero of=#{path} bs=4096 count=64 2>/dev/null && sync")
          checksum = measure(result, :sha256_ms, "exec", "sha256sum", path)
          raise "invalid checksum" unless checksum.split.first == Digest::SHA256.hexdigest("\0" * 262144)
          payload = measure(result, :read_ms, "exec", "head", "-c", "65536", path)
          raise "invalid payload" unless payload == "\0" * 65536
          raise "provision failed" unless measure(result, :provision_ms, "provision") == "Hello from vsock!\n"
          result[:after_mib], result[:peak_mib] = memory(pid)
          measure(result, :halt_ms, "halt")
        ensure
          capture(@cli, "halt") if File.socket?(".unspin/control.sock")
        end
      end
    end
    result
  end
end

$stdout.sync = true
ENV["SPINEL_WORKERS"] = "2"
ENV["WARDITE_MIR_WORKERS"] ||= "1"
abort "WARDITE_MIR_WORKERS must be 1..8" unless Integer(ENV.fetch("WARDITE_MIR_WORKERS")).between?(1, 8)
ENV["WARDITE_TRACE"] = "1"
ENV["WARDITE_MIR_JIT"] = "0"
roots = ARGV.empty? ? [File.expand_path("..", __dir__)] : ARGV.map { |path| File.expand_path(path) }
execs = Integer(ENV.fetch("EXECS", "5"))
rounds = Integer(ENV.fetch("ROUNDS", "4"))
abort "ROUNDS and EXECS must be positive" unless rounds.positive? && execs.positive?
variants = roots.map { |root| AlpineBenchmark.new(root, execs) }
rounds.times do |round|
  variants.rotate(round).each { |variant| puts JSON.generate(variant.run(round + 1)) }
end
