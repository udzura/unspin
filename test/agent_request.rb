# frozen_string_literal: true

# Exercise transport failures without depending on VM scheduling.
require_relative "../lib/unspin/vm"
require_relative "../lib/unspin/agent"
require_relative "../vendor/packages/wardite-unkernel-0.4.1/lib/wardite/unkernel/tty"

class Peer
  attr_reader :requests

  def initialize(greeting, *replies)
    @greeting = greeting
    @replies = replies
    @requests = []
  end

  def connect(port, service)
    raise "unexpected port" unless port == 5000
    raise "early request" unless service.open.empty?
    raise "partial greeting" unless service.feed(@greeting.byteslice(0, 3)).empty?
    request = service.feed(@greeting.byteslice(3..))
    @requests << request unless request.empty?
    @replies.each { |bytes| service.feed(bytes) }
    service.close(:closed)
    self
  end

  def cancel(stream)
    raise "wrong stream" unless stream.equal?(self)
  end
end

def command(peer)
  vm = Object.new
  vm.instance_variable_set(:@vsock, peer)
  endpoint = {"port" => 5000, "cookie" => "a" * 32, "exec" => true}
  Unspin::Agent.new(endpoint).exec(vm, ["printf", "%s", ""], "\0\xff".b)
end

def frame(tag, data)
  tag.b + [data.bytesize].pack("V") + data.b
end

hello = "USA1" + "a" * 32
data = frame("O", "a\0") + frame("R", "b\xff") + frame("O", "z") + frame("X", "\0\x07")
peer = Peer.new(hello, data.byteslice(0, 2), data.byteslice(2, 5), data.byteslice(7..))
result = command(peer)
raise "argv or input" unless peer.requests == ["E".b + [11, 2].pack("V2") + "printf\0%s\0\0\0\xff".b]
raise "bad streams" unless result.stdout == "a\0z" && result.stderr == "b\xff".b && result.exitstatus == 7

peer = Peer.new("USA1" + "b" * 32)
raise "sent to another listener" if command(peer) || !peer.requests.empty?

[[], [frame("O", "partial")], [frame("X", "\xff")], [frame("J", "{}")]].each do |frames|
  peer = Peer.new(hello, *frames)
  begin
    command(peer)
    raise "accepted incomplete or malformed response"
  rescue IOError
    raise "replayed exec" unless peer.requests.size == 1
  end
end
puts "Guest handshake, split/coalesced frames and no exec replay OK"
