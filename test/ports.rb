# frozen_string_literal: true

require_relative "../lib/unspin/ports"

def report(bindings, listeners)
  json = JSON.generate({"version" => 1, "listeners" => listeners})
  Unspin::Ports.report("web", bindings, json)
end

bindings = [[8000, 80], [8001, 81], [8002, 82], [8003, 83], [8004, 84], [8005, 80]]
listeners = [
  [90, "10.0.2.15"], [80, "0.0.0.0"], [81, "127.0.0.2"], [81, "127.0.0.1"],
  [83, "10.0.2.16"], [84, "127.0.0.1"], [84, "10.0.2.15"], [84, "10.0.2.15"],
  [89, "127.0.0.1"]
].map { |port, ip| {"port" => port, "address" => ip} }

result = report(bindings, listeners)
raise result.inspect unless result["name"] == "web"
rows = result.fetch("ports")
raise rows.inspect unless rows.map { |r| r.values_at("host_port", "guest_port", "state") } == [
  [8000, 80, "listening"],
  [8001, 81, "loopback_only"],
  [8002, 82, "not_listening"],
  [8003, 83, "address_mismatch"],
  [8004, 84, "listening"],
  [8005, 80, "listening"],
  [nil, 89, "loopback_only"],
  [nil, 90, "listening"]
]
raise unless rows.first["host_address"] == "127.0.0.1" && rows.last["host_address"].nil?
raise unless rows[2]["listen_addresses"].empty?
raise unless rows[4]["listen_addresses"] == ["10.0.2.15", "127.0.0.1"]
raise unless report([], []) == {"name" => "web", "ports" => []}

# Reject bad agent data instead of reporting every forward as unbound.
[{"version" => 2, "listeners" => []}, {"version" => 1}, {"version" => 1, "listeners" => {}}].each do |bad|
  begin
    Unspin::Ports.report("web", bindings, JSON.generate(bad))
  rescue RuntimeError => e
    next if e.message.include?("unsupported")
  end
  raise "accepted #{bad.inspect}"
end
[[nil, "127.0.0.1"], [0, "0.0.0.0"], [65536, "127.0.0.1"], [80, "127.1"],
 [80, "256.1.2.3"], [80, "127.0.0.1\n"], [80, nil]].each do |port, ip|
  begin
    report(bindings, [{"port" => port, "address" => ip}])
  rescue RuntimeError => e
    next if e.message.include?("invalid")
  end
  raise "accepted #{[port, ip].inspect}"
end
puts "TCP forwarding report OK"
