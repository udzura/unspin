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
      end

      def call(vm, port, timeout: 180)
        # The pinned Session owns the mux but has no public stream accessor.
        mux = vm.instance_variable_get(:@vsock)
        raise IOError, "missing guest vsock" unless mux
        stream = mux.connect(port, self)
        event = @events.pop(timeout: timeout)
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
          return message
        end

        if @buffer.bytesize >= 5
          tag, size = @buffer.unpack("aV")
          if tag != "J" || size > 16 * 1024 * 1024
            @events << IOError.new("invalid agent response")
          elsif @buffer.bytesize >= size + 5
            @events << Wardite::Unkernel::Result.new(@buffer.byteslice(5, size), "", 0)
          end
        end
        "".b
      end

      def close(_reason)
        @events << (@payload || @read_only ? :unavailable : EOFError.new("guest agent disconnected"))
      end
    end
  end
end
