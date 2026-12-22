# frozen_string_literal: true

require "stringio"
require "tmpdir"
require_relative "../lib/unspin/boot_log"

class Terminal < StringIO
  def tty? = true
  def winsize = [20, 30]
end

ENV["TERM"] = "xterm"
ENV.delete("NO_COLOR")
tty = Terminal.new
log = Unspin::BootLog.new(tty)
log.write("starting\n")
log.draw
tty.truncate(0)
tty.rewind
log.write((1..7).map { |i| "line #{i}\r\n" }.join)
log.draw
screen = tty.string
raise "cursor did not return" unless screen.start_with?("\e[1A")
raise "expected last five lines" unless screen.scan(/line \d/) == (3..7).map { |i| "line #{i}" }
raise "boot color leaked" unless screen.lines.all? { |line| line.include?("\e[36m│ ") && line.end_with?("\e[39m\n") }
log.write("起動" * 50 + "\n")
log.draw
last = screen.lines.last.delete_prefix("\r\e[2K\e[36m").delete_suffix("\e[39m\n")
raise "wrapped line" unless last.bytesize < tty.winsize.last && last.valid_encoding?

ENV["NO_COLOR"] = "1"
mono = Terminal.new
log = Unspin::BootLog.new(mono)
log.write("ready\n")
log.draw
raise "NO_COLOR lost the boot window" unless mono.string == "\r\e[2K│ ready\n"
ENV.delete("NO_COLOR")

ENV["TERM"] = "dumb"
dumb = Terminal.new
Unspin::BootLog.new(dumb).write("ready\n")
raise "unexpected terminal controls" unless dumb.string == "ready\n"
ENV["TERM"] = "xterm"

plain = StringIO.new
log = Unspin::BootLog.new(plain)
log.write("A\r\n\e[3")
log.write("1mB\e[0m\n\xffC\n".b)
log.write("~ \e[6n")
log.write("ready\n")
log.draw
raise "bad redirected log" unless plain.string == "A\nB\n\uFFFDC\nready\n"
Dir.mktmpdir("unspin-log") do |dir|
  path = File.join(dir, "boot.log")
  File.write(path, "previous boot\n" * 30)
  File.chmod(0o644, path)
  Unspin::BootLog.record(path, "demo") do |log|
    log.write("first\r\n\e[3")
    raise "boot log not live" unless File.read(path) == "Starting demo (Alpine)...\nfirst\n"
    log.write("1msecond\e[0m\n~ \e[6n")
  end
  raise "bad saved log" unless File.read(path) == "Starting demo (Alpine)...\nfirst\nsecond\n"
  raise "boot log permissions" unless File.stat(path).mode & 0o777 == 0o600

  link = File.join(dir, "link")
  File.symlink(path, link)
  begin
    Unspin::BootLog.record(link, "demo") { raise "followed a symlink" }
  rescue Errno::ELOOP
    # The log must never truncate a symlink target.
  end
end
puts "Boot window, plain output and saved log OK"
