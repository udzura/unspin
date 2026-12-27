# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"

script = File.expand_path("../script/link-packages.rb", __dir__)
Dir.mktmpdir("unspin-vendor") do |dir|
  Dir.chdir(dir) do
    packages = %w[wardite wardite-unkernel]
    packages.each do |name|
      %w[1.0 2.0-rc1 9.0].each { |v| FileUtils.mkdir_p("vendor/packages/#{name}-#{v}") }
    end
    run = lambda do |version|
      tree = {deps: packages.map { |name| {name: name, version: version} }}
      Open3.capture3(RbConfig.ruby, script, stdin_data: JSON.generate(tree))
    end

    %w[1.0 1.0 2.0-rc1].each do |version|
      _, err, status = run.call(version)
      raise err unless status.success?
      packages.each do |name|
        raise "wrong #{name}" unless File.identical?("vendor/#{name}", "vendor/packages/#{name}-#{version}")
      end
    end
    _, err, status = run.call("3.0")
    raise "used a stale version" if status.success? || !err.include?("Missing vendor/packages/wardite-3.0")
  end
end
puts "Vendored dependency selection and refresh OK"
