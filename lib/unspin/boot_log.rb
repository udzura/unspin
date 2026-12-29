# frozen_string_literal: true

module Unspin
  # Serial output can split a line (or a terminal escape) across packets.
  # Only control the cursor on a terminal, and never replay guest controls.
  class BootLog
    LINES = 5

    def self.heading(name, image = "alpine")
      label = image == "alpine" ? "Alpine" : image
      "Starting #{name} (#{label})..."
    end

    # The daemon holds the project lock before replacing the previous log.
    def self.record(path, name, image = "alpine")
      flags = File::WRONLY | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      File.open(path, flags, 0o600) do |file|
        stat = file.stat
        raise "expected a private regular file at #{path}" unless stat.file? && stat.nlink == 1
        file.chmod(0o600)
        file.truncate(0)
        file.sync = true
        file.puts(heading(name, image))
        yield new(file)
      end
    end

    def initialize(io)
      @io = io
      @terminal = io.tty? && ENV["TERM"] != "dumb"
      @color = @terminal && ENV["NO_COLOR"].to_s.empty?
      @partial = +"".b
      @lines = []
      @drawn = 0
      @last = 0.0
    end

    def write(data)
      @partial << data.b
      while (end_at = @partial.index("\n"))
        line = @partial.slice!(0, end_at + 1)
        line.gsub!(/\e\[[0-?]*[ -\/]*[@-~]/n, "")
        line.force_encoding("UTF-8").scrub!
        line.gsub!(/[[:cntrl:]]/, "")
        next if line.empty?
        if @terminal
          @dirty = true
          @lines << line
          @lines.shift if @lines.size > LINES
        else
          @io.puts(line)
        end
      end
      # Ignore an unfinished login prompt and bound unterminated output.
      @partial.clear if @partial.end_with?("\e[6n")
      @partial = @partial.byteslice(-4096, 4096) if @partial.bytesize > 4096
      draw if @terminal && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @last >= 0.05
    end

    def draw
      return unless @dirty
      rows, columns = @io.winsize
      height = rows > 0 ? [[rows - 2, 1].max, LINES].min : LINES
      width = columns > 0 ? columns : 80
      lines = @lines.last(height)
      out = +""
      out << "\e[#{@drawn}A" if @drawn > 0
      lines.each do |line|
        # Clipping by bytes also leaves room for double-width characters.
        text = width >= 5 ? "│ " + line : line
        text = text.byteslice(0, width - 1).scrub("")
        text = "\e[36m#{text}\e[39m" if @color
        out << "\r\e[2K" << text << "\n"
      end
      @io.write(out)
      @io.flush
      @dirty = false
      @drawn = lines.size
      @last = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
