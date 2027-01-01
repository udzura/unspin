# frozen_string_literal: true

require "tmpdir"
require_relative "../lib/unspin/provision_cache"

# Use real manifests and checksums with small stand-ins for RAM and disk.
class CacheBuilder
  def initialize(config, &hook)
    @config = config.merge("instance" => "provision")
    @hook = hook
  end

  def stage(root)
    File.open("builds", "a") { |io| io.puts "once" }
    Dir.mktmpdir(".provision-", root) do |dir|
      path = File.join(dir, "snapshot")
      devices = {"guest" => "alpine", "data" => true, "net" => "true"}
      metadata = Unspin::Snapshots.metadata(@config, "console")
      Wardite::Unkernel::Snapshot.create(path, devices, metadata) do |memory, disk, _|
        memory.write("ram")
        File.open(disk, "wx", 0o600) { |file| file.write("disk") }
      end
      @hook&.call(path)
      yield path
    end
    {"code" => 0}
  end
end

def rejects(pattern)
  yield
  raise "expected failure"
rescue StandardError => error
  raise unless pattern.match?(error.message)
end

def cache(config, &hook)
  key = Unspin::ProvisionKey.new(config, binary: "vm")
  Unspin::ProvisionCache.new(config, key: key, builder: CacheBuilder, &hook)
end

Dir.mktmpdir("unspin-cache") do |dir|
  Dir.chdir(dir) do
    File.write("vm", "vm")
    File.write("deps.lock", "never copy this")
    template = Unspin::Config.new
    template.network :enabled
    template.forward guest: 80, host: 8080
    template.provision :shell, inline: "echo private-value"
    template.provision_cache.inputs = ["deps.lock"]
    config = template.settings.merge("template" => "web")
    workers = 4.times.map do
      Thread.new do
        cache(config).with_snapshot do |path, source, message, result|
          raise "saved ports or scripts" unless source["forwards"].empty? && source["scripts"].empty?
          raise "incorrect result" unless message.include?(result ? "miss" : "hit")
          File.open("#{path}.lock", "r+") do |file|
            raise "unlocked during restore" if file.flock(File::LOCK_EX | File::LOCK_NB)
          end
          path
        end
      end
    end
    paths = workers.map(&:value)
    raise "more than one build" unless paths.uniq.size == 1 && File.readlines("builds").size == 1
    path = paths.first
    root = Unspin::ProvisionCache::DIRECTORY
    raise "wrong store" unless File.dirname(path) == root && Unspin::Snapshots.list.empty?
    raise "leaked inputs" if Dir["#{path}/*.json"].any? { |p| File.read(p).match?(/private-value|deps.lock|never copy/) }
    raise "insecure directory" unless File.stat(path).mode & 0o077 == 0

    changed = config.merge("name" => "changed")
    rejects(/write failed/) do
      cache(changed) { raise "write failed" }.with_snapshot { raise "restored after failure" }
    end
    rejects(/inputs changed/) do
      cache(changed) { File.write("deps.lock", "new contents") }.with_snapshot { raise "restored stale save" }
    end
    entries = Dir.children(root).reject { |file| file.end_with?(".lock") }
    raise "published partial entry" unless entries == [File.basename(path)]
    cache(config).with_snapshot do |other, _, message|
      raise message unless other != path && message.include?("changed: inputs")
    end
    File.write("deps.lock", "never copy this")
    cache(config).with_snapshot { |p, _, msg| raise msg unless p == path && msg.include?("hit") }

    %w[miss hit].each do |decision|
      cache(config.merge("kernel" => "ebpf")).with_snapshot do |other, source, message|
        raise message unless other != path && message.include?(decision) && source.fetch("kernel") == "ebpf"
      end
    end
    cache(config).with_snapshot { |p, _, msg| raise msg unless p == path && msg.include?("hit") }

    broken = -> { cache(config).with_snapshot { raise "restored broken entry" } }
    count = File.size("builds")
    File.chmod(0o755, path)
    rejects(/invalid provision cache.*private directory/, &broken)
    File.chmod(0o700, path)
    memory = File.join(path, "memory.bin")
    File.chmod(0o644, memory)
    rejects(/private provision cache file/, &broken)
    File.chmod(0o600, memory)
    File.link(memory, "alias")
    rejects(/private provision cache file/, &broken)
    File.unlink("alias")
    File.rename(memory, "original")
    File.symlink(File.absolute_path("original"), memory)
    rejects(/private provision cache file/, &broken)
    File.rename("original", memory)
    %w[memory.bin disk.bin manifest.json cache.json].each do |name|
      file = File.join(path, name)
      original = File.binread(file)
      File.binwrite(file, "truncated")
      rejects(/invalid provision cache/, &broken)
      File.binwrite(file, original)
    end
    raise "corruption treated as a miss" unless File.size("builds") == count
    # A different key must fail even with valid guest checksums.
    cache(changed).with_snapshot do |other, _, _|
      FileUtils.cp(File.join(other, "cache.json"), File.join(path, "cache.json"))
    end
    count = File.size("builds")
    rejects(/identity or manifest mismatch/, &broken)
    File.chmod(0o644, "#{path}.lock")
    rejects(/private provision cache file/, &broken)
    File.chmod(0o600, "#{path}.lock")
    File.rename(path, "moved")
    File.symlink(File.absolute_path("moved"), path)
    rejects(/invalid provision cache/, &broken)
    raise "corruption treated as a miss" unless File.size("builds") == count
  end
end
puts "Concurrent builds, locked restore, input changes, publication and corruption checks OK"
