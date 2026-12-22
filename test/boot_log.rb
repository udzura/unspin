# frozen_string_literal: true

require "stringio"
require_relative "../lib/unspin/boot_log"

class Terminal < StringIO
  def tty? = true
  def winsize = [20, 30]
end

ENV["TERM"] = "xterm"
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
log.write("起動" * 50 + "\n")
log.draw
last = screen.lines.last.delete_prefix("\r\e[2K").chomp
raise "wrapped line" unless last.bytesize < tty.winsize.last && last.valid_encoding?

plain = StringIO.new
log = Unspin::BootLog.new(plain)
log.write("A\r\n\e[3")
log.write("1mB\e[0m\n\xffC\n".b)
log.write("~ \e[6n")
log.write("ready\n")
log.draw
raise "bad redirected log" unless plain.string == "A\nB\n\uFFFDC\nready\n"
puts "Boot window and plain output OK"
