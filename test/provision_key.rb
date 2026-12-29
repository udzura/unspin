# frozen_string_literal: true

require "tmpdir"
require_relative "../lib/unspin/provision_key"

def key(config, template = "web")
  source = config.settings.merge("template" => template)
  Unspin::ProvisionKey.new(source, binary: "vm")
end

def rejects(pattern)
  yield
  raise "expected failure"
rescue ArgumentError, RuntimeError => error
  raise unless pattern.match?(error.message)
end

Dir.mktmpdir("unspin-key") do |dir|
  Dir.chdir(dir) do
    File.write("vm", "first build")
    File.write("setup.sh", "echo secret")
    File.binwrite("lock", "\0\xff")
    FileUtils.cp("lock", "other")
    File.write("Unfile", <<~'RUBY')
      File.open("evaluations", "a") { |file| file.puts "once" }
      Unspin.configure do |c|
        c.vm.template :web do |vm|
          vm.network :enabled
          vm.provision :shell, path: "setup.sh", privileged: false
          vm.provision_cache.inputs = ["lock"]
        end
      end
    RUBY
    source = Unspin.read_config("web").merge("template" => "web")
    baseline = Unspin::ProvisionKey.new(source, binary: "vm")
    File.write("setup.sh", "echo different")
    raise "read the shell file twice" unless Unspin::ProvisionKey.new(source, binary: "vm").digest == baseline.digest
    raise "evaluated twice" unless File.read("evaluations") == "once\n"
    original = Unspin::Images.send(:remove_const, :CAPATH_SHA256)
    begin
      Unspin::Images.const_set(:CAPATH_SHA256, Digest::SHA256.hexdigest("updated trust roots"))
      updated = Unspin::ProvisionKey.new(source, binary: "vm")
      raise "reused stale CA directory" if updated.digest == baseline.digest
    ensure
      Unspin::Images.send(:remove_const, :CAPATH_SHA256)
      Unspin::Images.const_set(:CAPATH_SHA256, original)
    end
    changed = Unspin.read_config("web").merge("template" => "web")
    raise "stale script" if Unspin::ProvisionKey.new(changed, binary: "vm").digest == baseline.digest
    raise "disclosed input" unless baseline.parts.values.all? { |part| /\A[0-9a-f]{64}\z/.match?(part) }

    # Host port assignments and names are applied to the restored guest.
    copy = source.merge("instance" => "copy", "ports" => [[8080, 80]], "forwards" => [["auto", 80]])
    raise "instance leaked into key" unless Unspin::ProvisionKey.new(copy, binary: "vm").digest == baseline.digest
    # A new wait limit applies only when a script actually runs.
    longer = source.merge("scripts" => source.fetch("scripts").map { |s| s.merge("timeout" => 1200) })
    raise "timeout invalidated a completed build" unless Unspin::ProvisionKey.new(longer, binary: "vm").digest == baseline.digest
    {"name" => "other", "template" => "other", "persistent" => false, "gc_full_interval" => 32,
     "idle_gc" => true, "kwemu_jit" => true, "wasi" => true, "wasi_cache" => true,
     "share" => dir, "share_target" => "/mnt/src", "network" => Unspin::Network.new(:disabled).settings,
     "scripts" => [{"user" => "0", "script" => "echo secret"}]}.each do |field, value|
      other = Unspin::ProvisionKey.new(source.merge(field => value), binary: "vm")
      raise "ignored #{field}" if other.digest == baseline.digest
    end

    config = Unspin::Config.new
    config.provision :shell, inline: "echo 1"
    config.provision :shell, inline: "echo 2"
    config.provision_cache.inputs = ["lock"]
    original = key(config)
    config.provision_cache.inputs = ["./lock", "lock"]
    raise "duplicate files" unless key(config).digest == original.digest
    config.scripts.reverse!
    raise "script order" if key(config).digest == original.digest
    config.scripts.reverse!
    config.provision_cache.inputs = ["other"]
    raise "input path" if key(config).digest == original.digest
    config.provision_cache.inputs = ["lock"]
    File.binwrite("lock", "\0\xfe")
    rejects(/inputs changed/) { original.verify! }
    raise "input contents" if key(config).digest == original.digest
    before = key(config)
    FileUtils.cp("lock", "replacement")
    File.rename("replacement", "lock")
    rejects(/inputs changed/) { before.verify! }
    raise "file identity leaked into key" unless key(config).digest == before.digest
    fresh = key(config)
    fresh.verify!
    File.write("vm", "different build")
    rejects(/inputs changed/) { fresh.verify! }
    raise "vm binary" if key(config).digest == fresh.digest
    ["lock", ["missing"], [dir], [nil]].each do |bad|
      config.provision_cache.inputs = bad
      rejects(/input/) { config.settings }
    end

    fingerprint = lambda do |&block|
      template = Unspin::Config.new
      template.network(:restricted, &block)
      key(template).digest
    end
    base = fingerprint.call { |net| net.allow "api.example", port: 443 }
    same = fingerprint.call do |net|
      net.on_setup {}
      net.allow "API.example", port: 443
      net.allow "api.example", port: 443
    end
    raise "non-canonical policy" unless base == same
    changed = fingerprint.call { |net| net.allow "api.example", port: 80 }
    raise "ignored runtime policy" if base == changed
    [:deny, :via].each do |rule|
      modified = fingerprint.call do |net|
        net.allow "api.example", port: 443
        net.on_setup do |setup|
          rule == :via ? setup.via(:vsock) : setup.deny("api.example", port: 443)
        end
      end
      raise "ignored #{rule}" if modified == base
    end
  end
end
puts "Provision identities, evaluated scripts, declared files and effective network policies OK"
