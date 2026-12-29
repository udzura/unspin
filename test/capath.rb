# frozen_string_literal: true

require "openssl"
require "socket"
require "timeout"
require_relative "../vendor/wardite-unkernel/lib/wardite/unkernel"

# A self-signed local endpoint. Trust it first through the hashed directory,
# then through a replacement bundle, all inside a disposable guest.
key = OpenSSL::PKey::EC.generate("prime256v1")
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = 1
cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=origin.test")
cert.public_key = key
cert.not_before = Time.now - 86400
cert.not_after = Time.now + 86400
cert.add_extension(OpenSSL::X509::ExtensionFactory.new.create_extension("subjectAltName", "DNS:origin.test"))
cert.sign(key, OpenSSL::Digest::SHA256.new)
context = OpenSSL::SSL::SSLContext.new
context.cert = cert
context.key = key

def guest(vm, *args, stdin: "")
  r = vm.exec(*args, user: "0", stdin: stdin, timeout: 60)
  raise r.stderr unless r.success?
  r.stdout
end

def fetch(vm, name, *env, ok: false)
  result = vm.exec("env", *env, "wget", "-T", "120", "-O", "-", "https://#{name}/", timeout: 150)
  if ok
    raise result.stderr unless result.success? && result.stdout == "ok\n"
  else
    if result.success? || !result.stderr.include?("certificate verify failed")
      raise "expected verification failure: #{result.stderr}"
    end
  end
end

TCPServer.open("127.0.0.1", 0) do |listener|
  server = OpenSSL::SSL::SSLServer.new(listener, context)
  thread = Thread.new do
    loop do
      client = nil
      begin
        client = server.accept
        Timeout.timeout(30) do
          while (line = client.gets) && line != "\r\n"
          end
          client.write("HTTP/1.0 200 OK\r\nContent-Length: 3\r\n\r\nok\n")
        end
      rescue OpenSSL::SSL::SSLError
        # The guest also tests rejected certificates.
      ensure
        client&.close
      end
    end
  end
  connect = ->(_host, _port) { TCPSocket.new("127.0.0.1", listener.local_address.ip_port) }
  relay = {agent: ENV.fetch("UNSPIN_AGENT"), via: :slirp, connect: connect,
           allow: [["origin.test", 443], ["wrong.test", 443]]}
  Wardite::Unkernel.boot(net: true, network_relay: relay, kwnet_path: ENV["KWNET_PATH"], host_command: ARGV) do |vm|
    dir = "/usr/lib/unspin/certs"
    roots = OpenSSL::X509::Certificate.load(guest(vm, "cat", "/etc/ssl/cert.pem"))
    certs = OpenSSL::X509::Certificate.load(guest(vm, "sh", "-ec", "cat #{dir}/*"))
    raise "different trust roots" unless roots.map(&:to_der).sort == certs.map(&:to_der).sort
    name = "%08x.0" % cert.subject.hash
    guest(vm, "sh", "-ec", "test ! -e #{dir}/#{name} && cat > #{dir}/#{name}", stdin: cert.to_pem)
    fetch(vm, "origin.test", ok: true)
    fetch(vm, "wrong.test")
    fetch(vm, "origin.test", "SSL_CERT_FILE=/dev/null")
    fetch(vm, "origin.test", "SSL_CERT_DIR=/tmp")
    # Replacing the guest bundle must retire the entire precomputed CApath.
    guest(vm, "sh", "-ec", "cat > /etc/ssl/cert.pem", stdin: roots.first.to_pem)
    fetch(vm, "origin.test")
    guest(vm, "sh", "-ec", "cat > /etc/ssl/cert.pem", stdin: cert.to_pem)
    fetch(vm, "origin.test", ok: true)
  end
ensure
  thread&.kill&.join
end
puts "Alpine trust roots, wget verification, OpenSSL overrides and CA updates OK"
