# frozen_string_literal: true

require "timeout"

module Unspin
  class Agent
    # A fresh vsock stream per request. Only a verified greeting releases
    # the payload. A disconnect after this point must never replay a command.
    class Request
      def initialize(cookie, payload)
        @hello = "USA1#{cookie}".b
        @payload = payload
        @read_only = %w[S P].include?(payload)
        @buffer = +"".b
        @events = Queue.new
        @result = Wardite::Unkernel::Result.new(+"".b, +"".b)
      end

      def call(vm, port, timeout: 180)
        # The pinned Session owns the mux but has no public stream accessor.
        mux = vm.instance_variable_get(:@vsock)
        raise IOError, "missing guest vsock" unless mux
        stream = mux.connect(port, self)
        event = @events.pop(timeout: [timeout, 5].min)
        if !event
          # Serialize cancellation with feed before deciding whether the
          # command could have been sent as the handshake timed out.
          mux.cancel(stream)
          stream = nil
          return nil if @payload
        elsif event == :sent
          event = @events.pop(timeout: timeout)
        end
        raise Timeout::Error, "guest agent timed out" unless event
        return nil if event == :unavailable
        raise event if event.is_a?(Exception)
        event
      ensure
        mux.cancel(stream) if stream
      end

      def open = "".b

      def feed(bytes)
        @buffer << bytes
        if @payload
          return "".b if @buffer.bytesize < @hello.bytesize
          unless @buffer == @hello
            @events << :unavailable
            return "".b
          end
          @buffer.clear
          message = @payload
          @payload = nil
          @events << :sent
          return message
        end

        while @buffer.bytesize >= 5
          tag, size = @buffer.unpack("aV")
          if size > 16 * 1024 * 1024
            @events << IOError.new("oversized agent response")
            break
          end
          break if @buffer.bytesize < size + 5
          data = @buffer.byteslice(5, size)
          @buffer = @buffer.byteslice(5 + size..)
          accept(tag, data)
        end
        "".b
      end

      def close(_reason)
        @events << (@payload || @read_only ? :unavailable : EOFError.new("guest agent disconnected"))
      end

      private

      def accept(tag, bytes)
        if @read_only && tag == "J"
          @events << Wardite::Unkernel::Result.new(bytes, "", 0)
        elsif !@read_only && tag == "O"
          @result.stdout << bytes
        elsif !@read_only && tag == "R"
          @result.stderr << bytes
        elsif !@read_only && tag == "X" && bytes.bytesize == 2 && bytes.getbyte(0) <= 1
          how, status = bytes.unpack("CC")
          how.zero? ? @result.exitstatus = status : @result.termsig = status
          @events << @result
        elsif tag == "!"
          @events << IOError.new("unspin-agent: #{bytes}")
        else
          @events << IOError.new("invalid agent response")
        end
      end
    end
  end
end
