# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Unspin
  module Skill
    DESTINATIONS = {
      "codex" => ".agents/skills/unspin",
      "claude-code" => ".claude/skills/unspin"
    }.freeze

    # The package builder reads the same files as the source CLI.
    def self.files(root)
      files = {}
      Dir.glob("**/*", base: root).each do |name|
        path = File.join(root, name)
        stat = File.lstat(path)
        next if stat.directory?
        raise "expected a regular skill file at #{path}" unless stat.file?
        files[name] = File.binread(path)
      end
      raise "missing #{root}/SKILL.md" unless files.key?("SKILL.md")
      files
    end

    def self.install(args)
      if args.empty?
        paths = DESTINATIONS.values
      elsif args.size == 2 && args.first == "--agent" && DESTINATIONS.key?(args.last)
        paths = [DESTINATIONS.fetch(args.last)]
      else
        raise ArgumentError, "usage: unspin install-skill [--agent codex|claude-code]"
      end

      if BUNDLED
        require_relative "bundled_skill"
        # Embedded literals are UTF-8. Compare the same bytes as File.binread.
        contents = BUNDLED_SKILL.transform_values(&:b)
      else
        contents = files(File.join(ROOT, "skills/unspin"))
      end

      # Check all destinations before creating either copy. Never follow
      # project links into another checkout or a user's personal skills.
      pending = paths.reject do |path|
        next false unless directory?(path)
        raise "skill differs at #{path}. Move it aside before installing" unless files(path) == contents
        puts "Already installed: #{path}"
        true
      end
      pending.each do |path|
        parent = File.dirname(path)
        FileUtils.mkdir_p(parent)
        Dir.mktmpdir(".install-", parent) do |tmp|
          stage = File.join(tmp, "unspin")
          contents.each do |name, data|
            file = File.join(stage, name)
            FileUtils.mkdir_p(File.dirname(file))
            File.binwrite(file, data)
          end
          File.rename(stage, path)
        end
        puts "Installed: #{path}"
      end
      0
    end

    def self.directory?(path)
      current = "."
      path.split("/").each do |part|
        current = File.join(current, part)
        raise "expected a directory at #{current}" unless File.lstat(current).directory?
      end
      true
    rescue Errno::ENOENT
      false
    end
  end
end
