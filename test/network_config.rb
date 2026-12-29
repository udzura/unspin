# frozen_string_literal: true

require_relative "../lib/unspin/config"

def rejects
  yield
  raise "accepted invalid network settings"
rescue ArgumentError
  # Expected.
end

# Only the saved state reader accepts booleans. The VM gets an actual boolean.
[true, false].each do |enabled|
  config = Unspin::Config.new
  config.forward(guest: 80, host: :auto) if enabled
  config.network(enabled ? :enabled : :disabled)
  settings = config.settings
  network = settings.fetch("network")
  raise network.inspect unless network == {"version" => 1, "mode" => (enabled ? "enabled" : "disabled")}
  raise network.inspect unless Unspin::Network.nic?(network) == enabled
  [network, enabled].each do |saved|
    raise "normalization" unless Unspin::Network.normalize(saved) == network
    copy = Unspin::Config.from_settings(settings.merge("network" => saved), settings.fetch("forwards"))
    raise "changed settings" unless copy.settings == settings
  end
end
[nil, "true", {}, {"version" => 1, "mode" => "enabled", "allow" => []},
 {"version" => 2, "mode" => "disabled"}, {"version" => 1, "mode" => "invalid"}].each do |saved|
  rejects { Unspin::Network.nic?(saved) }
end

network = Unspin::Network.new(:restricted) do |net|
  net.allow "api.github.com", port: 443
  net.on_setup do |n|
    n.deny "api.github.com", port: 443
    n.allow "api.github.com", port: 443
    n.allow "rubygems.org", port: 443
    n.allow "index.rubygems.org", port: 443
    n.allow "blocked.example", port: 80
    forbidden = [:on_setup, :interface_name=, :mtu=, :forward, :network]
    raise "setup can change devices" if forbidden.any? { |m| n.respond_to?(m) }
  end
  net.allow "GitHub.com", port: 443
  net.allow "github.com", port: 443
  net.allow "api.github.com", port: 80
  net.deny "blocked.example", port: 80
end
runtime = {via: :slirp, allow: [["api.github.com", 80], ["api.github.com", 443], ["github.com", 443]],
           deny: [["blocked.example", 80]]}
setup = {via: :slirp, allow: [["api.github.com", 80], ["github.com", 443], ["index.rubygems.org", 443],
                            ["rubygems.org", 443]], deny: [["api.github.com", 443], ["blocked.example", 80]]}
raise network.setup_policy.inspect unless network.setup_policy == setup
raise network.runtime_policy.inspect unless network.runtime_policy == runtime
require "json"
source = Unspin::Config.new(network: network).settings
raise "missing NIC" unless Unspin::Network.nic?(source.fetch("network"))
wire = JSON.parse(JSON.generate(source))
raise "lost setup" unless Unspin::Network.from_settings(wire, phase: "setup").runtime_policy == setup
restored = Unspin::Config.from_settings(wire, []).settings
saved = source["network_policies"]["runtime"]
raise "restored setup" unless restored["network_policies"] == {"runtime" => saved, "setup" => saved}
rejects { Unspin::Config.from_settings(source.except("network_policies"), []) }
rejects { Unspin::Config.from_settings(source.merge("network" => true), []) }
[nil, {}, saved.except("via"), saved.merge("via" => "nat"), saved.merge("via" => "vsock"),
 saved.merge("allow" => [["a.test", 0]]),
 saved.merge("allow" => [["a.test", 80, 443]]), saved.merge("allow" => saved["deny"]),
 saved.merge("deny" => nil), saved.merge("unknown" => 1)].each do |bad|
  rejects { Unspin::Config.from_settings(source.merge("network_policies" => {"runtime" => bad}), []) }
end
rejects do
  Unspin::Network.new(:restricted) do |net|
    223.times { |i| net.allow "h#{i}.test", port: 80 }
    net.on_setup { |n| n.deny "h1.test", port: 80; n.allow "extra.test", port: 80 }
  end.policies
end
rejects { Unspin::Network.new(:restricted) { |net| net.via :vsock } }
rejects { Unspin::Network.new(:restricted) { |net| net.on_setup { |s| s.via :vsock } } }

inherited = Unspin::Network.new(:restricted)
raise unless inherited.setup_policy == {via: :slirp, allow: [], deny: []}
inherited.via :slirp
inherited.allow "github.com", port: 443
raise unless inherited.runtime_policy == inherited.setup_policy
inherited.on_setup { |setup| setup.via :slirp }
raise unless inherited.runtime_policy == inherited.setup_policy
rejects { inherited.on_setup {} }
rejects { inherited.via :slirp }
rejects { inherited.allow "*.example.com", port: 443 }
rejects { inherited.deny "example.com", port: 0 }
rejects { Unspin::Network.new(:restricted) { |n| n.via :invalid } }
puts "Saved network modes, setup inheritance and deny precedence OK"
