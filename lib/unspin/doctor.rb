# frozen_string_literal: true

require "open3"

module Unspin
  # Inspect an installation without evaluating project code, downloading
  # files, repairing the cache or starting a guest.
  class Doctor
    def run
      @failed = false
      puts "unspin #{VERSION} on #{RUBY_DESCRIPTION}"
      puts "Home: #{Images::HOME}"
      check("VM") do
        VM.check_build
        version, status = Open3.capture2e(VM::BINARY, "--version")
        raise "unspin-vm --version failed. Reinstall unspin" unless status.success? && version.include?("Wardite ")
        version.strip
      end
      check("Controller") do
        require_relative "server"
        require_relative "../../vendor/wardite-unkernel/lib/wardite/unkernel/nine_p"
        "vsock and 9P loaded"
      end
      check("Guest agent") do
        raise "missing unspin-agent. Reinstall unspin or run script/setup" unless File.size?(Agent::BINARY)
        "unspin-agent available"
      end
      [[VM::CAPATH, Images::CAPATH_SHA256], [VM::DISTRO, Images::DISTRO_SHA256]].each do |path, digest|
        check(File.basename(path)) do
          VM.guest_archive(path, digest)
          "SHA-256 verified"
        end
      end
      check("Downloads") do
        raise "install curl for image downloads" unless system("curl", "--disable", "--version", out: File::NULL, err: File::NULL)
        "curl available"
      end
      if BUNDLED || File.executable?(VM::KWNET)
        check("Network") do
          VM.check_network
          # EOF on its frame input exits kwnet without opening a listener.
          raise "cannot run kwnet. Check libslirp" unless system([VM::KWNET, "kwnet"], in: File::NULL)
          "kwnet available"
        end
      else
        puts "INFO Network disabled. Install libslirp and run script/build-network or reinstall unspin"
      end

      check("Cache") do
        dir = Images::HOME
        while !File.exist?(dir) && !File.symlink?(dir)
          dir = File.dirname(dir)
        end
        raise "cannot write under #{dir}" unless File.directory?(dir) && File.writable?(dir)
        if dir == Images::HOME
          stat = File.lstat(dir)
          raise "expected a private cache directory" unless stat.directory? && stat.uid == Process.uid && (stat.mode & 0o022).zero?
        end
        "writable"
      end
      Images::SHA256.each do |name, digest|
        inspect_asset(name, File.join(Images::DIRECTORY, name)) { |path| Images.valid?(path, digest) }
      end
      if File.executable?(VM::BINARY)
        inspect_asset("unkernel.wmir", VM.cache_path) do |path|
          stamp = "#{path}.sha256"
          !File.symlink?(stamp) && File.file?(stamp) && File.stat(stamp).nlink == 1 &&
            Images.valid?(path, File.read(stamp, 128).to_s.strip)
        end
      end
      @failed ? 1 : 0
    end

    private

    def inspect_asset(name, path)
      if !File.exist?(path) && !File.symlink?(path)
        puts "INFO #{name} missing. Run unspin prepare or unspin up"
        return
      end
      check(name) do
        raise "invalid checksum or file. Run unspin prepare" unless yield(path)
        "SHA-256 verified"
      end
    end

    def check(label)
      puts "OK #{label}: #{yield}"
    rescue LoadError, StandardError => error
      @failed = true
      puts "FAIL #{label}: #{error.message}"
    end
  end
end
