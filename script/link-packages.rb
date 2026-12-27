# frozen_string_literal: true

require "json"

# Spin leaves older versions in vendor/packages. Resolve the active versions
# once during setup so the source CLI and the embedded CLI share the same
# require_relative paths, without needing spin or a lockfile at runtime.
deps = JSON.parse(STDIN.read).fetch("deps").to_h { |dep| [dep.fetch("name"), dep.fetch("version")] }
%w[wardite wardite-unkernel].each do |name|
  version = deps.fetch(name)
  abort "Invalid version for #{name}" unless /\A[0-9a-zA-Z][0-9a-zA-Z.+_-]*\z/.match?(version)
  target = "packages/#{name}-#{version}"
  abort "Missing vendor/#{target}. Run spin vendor first." unless File.directory?("vendor/#{target}")

  link = "vendor/#{name}"
  File.unlink(link) if File.symlink?(link)
  File.symlink(target, link)
end
