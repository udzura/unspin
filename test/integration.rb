# frozen_string_literal: true

require "tmpdir"
require "open3"

CLI = ENV.fetch("UNSPIN_CLI") { File.expand_path("../exe/unspin", __dir__) }

def run(*args, success: true)
  out, error, status = Open3.capture3(CLI, *args)
  raise "#{args.inspect} #{status}: #{out}#{error}" unless status.success? == success
  out + error
end

def in_project
  Dir.mktmpdir("unspin") do |dir|
    Dir.chdir(dir) do
      yield
    ensure
      run "halt"
    end
  end
end
