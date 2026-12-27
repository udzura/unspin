# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# The real guest transfer and concurrent callers are covered by test/agent.
module Unspin
  BUNDLED = false
end

Reply = Struct.new(:success?, :stdout, :stderr)

Dir.mktmpdir("unspin-readback") do |root|
  Unspin::ROOT = root
  require_relative "../lib/unspin/agent"

  bytes = "\x7fELF\x00\n\xff\n".b
  FileUtils.mkdir_p(File.dirname(Unspin::Agent::BINARY))
  File.binwrite(Unspin::Agent::BINARY, bytes)
  path = "/tmp/unspin-agent.Abcd1234"
  agent = Unspin::Agent.new
  guest = Object.new
  commands = []
  response = nil
  guest.define_singleton_method(:exec) do |*argv, user:, stdin: ""|
    raise "unexpected guest user" unless user == "user"
    commands << argv.first
    if argv.first == "/bin/sh"
      raise "unexpected upload" unless stdin == bytes
      Reply.new(true, response, "")
    elsif argv == [path, "serve"]
      raise "missing identifier" unless /\A[0-9a-f]{32}\z/.match?(stdin)
      Reply.new(true, "1040\n", "")
    else
      raise "unexpected path" unless argv.include?(path)
      Reply.new(true, "", "")
    end
  end

  reject = lambda do |message, expected|
    commands.clear
    begin
      agent.sample(guest, "stats")
      raise "accepted damaged upload"
    rescue RuntimeError => e
      raise unless e.message == message
    end
    raise commands.inspect unless commands == expected
  end

  # An invalid path must never reach chmod or cleanup.
  response = "/tmp/other\n".b + bytes
  reject.call("invalid agent path", ["/bin/sh"])

  # Corrupt a byte without changing the length, truncate, then append.
  [bytes.sub("E", "e"), bytes.chop, bytes + "\x00"].each do |bad|
    response = "#{path}\n".b + bad
    reject.call("unspin-agent readback mismatch", ["/bin/sh", "rm"])
  end

  response = "#{path}\n".b + bytes
  commands.clear
  endpoint = agent.send(:start, guest)
  raise endpoint.inspect unless endpoint.fetch("port") == 1040
  raise commands.inspect unless commands == ["/bin/sh", "chmod", path, "rm"]
end
puts "Agent readback, cleanup and retry OK"
