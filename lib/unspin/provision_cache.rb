# frozen_string_literal: true

require_relative "provision_key"
require_relative "snapshot_builder"

module Unspin
  class ProvisionCache
    ROOT = File.join(STATE, "provision-cache")
    DIRECTORY = File.join(ROOT, "v#{ProvisionKey::VERSION}")

    class BuildFailed < StandardError
      attr_reader :result

      def initialize(result)
        @result = result
        super("provisioning failed with status #{result.fetch('code')}")
      end
    end

    def initialize(config, key: ProvisionKey.new(config), builder: SnapshotBuilder, &progress)
      @config = config.merge("forwards" => [])
      @key = key
      @path = File.join(DIRECTORY, key.digest)
      @builder = builder.new(@config, &progress)
    end

    # Keep the lock through restore. A future writer or remover must use
    # the same stable lock file outside the entry it is replacing.
    def with_snapshot
      [STATE, ROOT, DIRECTORY].each { |dir| Instance.directory?(dir, create: true) }
      flags = File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open("#{@path}.lock", flags, 0o600) do |lock|
        check_file(lock.stat, lock.path)
        raise "cannot lock provision cache" unless lock.flock(File::LOCK_SH)
        unless present?
          lock.flock(File::LOCK_UN)
          raise "cannot lock provision cache" unless lock.flock(File::LOCK_EX)
        end

        # Another process may have completed this key while we waited.
        if present?
          source = verify(@path)
          @key.verify!
          decision = "hit"
        else
          decision = "miss (#{miss_reason})"
          @key.verify!
          result = @builder.stage(DIRECTORY) do |staged|
            write_index(staged)
            source = verify(staged)
            @key.verify!
            raise "provision cache entry already exists" if present?
            File.rename(staged, @path)
          end
          raise BuildFailed.new(result) unless result.fetch("code").zero?
        end
        yield @path, source, "Provision cache #{decision} [#{@key.digest[0, 12]}]", result
      end
    end

    private

    def present?
      File.exist?(@path) || File.symlink?(@path)
    end

    def check_file(stat, path)
      unless stat.file? && stat.uid == Process.uid && stat.nlink == 1 && (stat.mode & 0o077).zero?
        raise "expected a private provision cache file at #{path}"
      end
    end

    def read_file(path, limit)
      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        check_file(file.stat, path)
        data = file.read(limit + 1)
        raise "invalid cache file size" if !data || data.bytesize > limit
        data
      end
    end

    def index(dir)
      manifest = read_file(File.join(dir, "manifest.json"), 1 << 20)
      {"parts" => @key.parts, "manifest" => Digest::SHA256.hexdigest(manifest)}
    end

    def write_index(dir)
      File.open(File.join(dir, "cache.json"), "wx", 0o600) do |file|
        file.write(JSON.generate(index(dir)))
        file.fsync
      end
    end

    def read_index(dir)
      JSON.parse(read_file(File.join(dir, "cache.json"), 4096))
    end

    def verify(dir)
      Snapshots.private_directory(dir)
      files = %w[cache.json manifest.json memory.bin]
      files << "disk.bin" if @config.fetch("persistent")
      raise "unexpected files" unless Dir.children(dir).sort == files.sort
      files.each do |name|
        path = File.join(dir, name)
        check_file(File.lstat(path), path)
      end
      raise "cache identity or manifest mismatch" unless read_index(dir) == index(dir)
      source = Snapshots.verify_path(dir)
      unless source.fetch("template") == @config.fetch("template") && source.fetch("forwards").empty? &&
             Snapshots.settings(source) == Snapshots.settings(@config)
        raise "template or device settings mismatch"
      end
      source
    rescue StandardError => error
      raise "invalid provision cache #{@key.digest}: #{error.message}"
    end

    # Other keys are only diagnostic hints. A broken unrelated entry must
    # never prevent a new build, and no guest state is loaded from it.
    def miss_reason
      candidates = Dir.children(DIRECTORY).grep(/\A[0-9a-f]{64}\z/).filter_map do |key|
        dir = File.join(DIRECTORY, key)
        next unless Instance.directory?(dir)
        previous = read_index(dir).fetch("parts")
        next unless previous["template"] == @key.parts.fetch("template")
        [File.mtime(dir), previous]
      rescue StandardError
        next
      end
      return "no save for this template" if candidates.empty?
      previous = candidates.max_by(&:first).last
      changed = @key.parts.keys.select { |name| @key.parts[name] != previous[name] }
      changed.empty? ? "no matching save" : "changed: #{changed.join(', ')}"
    end
  end
end
