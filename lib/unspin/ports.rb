# frozen_string_literal: true

require "socket"

module Unspin
  module Ports
    # kwnet requires concrete ports. Keep the probes open until all the
    # automatic ports are distinct and disjoint from the fixed rules.
    def self.resolve(rules)
      sockets = []
      fixed = rules.map(&:first)
      rules.map do |host, guest|
        next [host, guest] unless host == "auto"
        loop do
          socket = TCPServer.new("127.0.0.1", 0)
          sockets << socket
          port = socket.local_address.ip_port
          break [port, guest] unless fixed.include?(port)
        end
      end
    ensure
      sockets.each(&:close)
    end

    # Another process can claim a port between the probe and kwnet's bind.
    # kwnet reports bind failures before the guest process starts.
    def self.bind(rules)
      tries = 0
      begin
        tries += 1
        ports = resolve(rules)
        yield ports.to_h
        ports
      rescue IOError => error
        conflict = ports && ports.each_with_index.any? do |(host, _), i|
          rules[i].first == "auto" && error.message == "cannot bind TCP port 127.0.0.1:#{host}"
        end
        raise unless conflict && tries < 3
        retry
      end
    end
  end
end
