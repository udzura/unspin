# frozen_string_literal: true

require "json"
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

    # kwnet passes its first DHCP address to slirp_add_hostfwd for every rule.
    FORWARD_TARGET = "10.0.2.15"

    def self.report(name, bindings, json)
      snapshot = JSON.parse(json)
      unless snapshot.is_a?(Hash) && snapshot["version"] == 1 && snapshot["listeners"].is_a?(Array)
        raise "unsupported unspin-agent ports response"
      end

      listeners = {}
      snapshot["listeners"].each do |entry|
        unless entry.is_a?(Hash) && entry["port"].is_a?(Integer) &&
               entry["port"].between?(1, 65535) && ipv4?(entry["address"])
          raise "invalid unspin-agent TCP listener"
        end
        (listeners[entry["port"]] ||= []) << entry["address"]
      end
      listeners.transform_values! { |addresses| addresses.uniq.sort }

      # Preserve the live rule order, including multiple forwards to one port.
      rows = bindings.map { |host, guest| row(host, guest, listeners.fetch(guest, [])) }
      (listeners.keys - bindings.map(&:last)).sort.each do |guest|
        rows << row(nil, guest, listeners.fetch(guest))
      end
      {"name" => name, "ports" => rows}
    end

    def self.ipv4?(address)
      return false unless address.is_a?(String) && address.bytesize <= 15
      octets = address.split(".", -1)
      octets.size == 4 && octets.all? { |o| o.to_i.between?(0, 255) && o.to_i.to_s == o }
    end

    def self.row(host, guest, addresses)
      state = if addresses.empty?
        "not_listening"
      elsif addresses.all? { |ip| ip.start_with?("127.") }
        "loopback_only"
      elsif host && !addresses.include?("0.0.0.0") && !addresses.include?(FORWARD_TARGET)
        "address_mismatch"
      else
        "listening"
      end
      {"host_address" => host && "127.0.0.1", "host_port" => host, "guest_port" => guest,
       "listen_addresses" => addresses, "state" => state}
    end
    private_class_method :ipv4?, :row
  end
end
