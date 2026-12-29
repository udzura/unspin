# frozen_string_literal: true

module Unspin
  # The stock kernel carries an uncompressed, four-byte aligned newc archive.
  # Linux unpacks concatenated archives in order. Extend just that custom
  # section in the compiler input, leaving the downloaded Wasm untouched.
  module Initrd
    SECTION = "\x0funkernel.initrd".b

    def self.append(wasm, archive)
      raise "invalid kernel" unless wasm.start_with?("\0asm\1\0\0\0".b)
      pos = 8
      while pos < wasm.bytesize
        id = wasm.getbyte(pos)
        pos += 1
        field = pos
        size = 0
        shift = 0
        loop do
          b = wasm.getbyte(pos)
          raise "invalid Wasm section size" unless b && (shift < 28 || (shift == 28 && b < 16))
          pos += 1
          size |= (b & 127) << shift
          break if b < 128
          shift += 7
        end
        finish = pos + size
        raise "truncated Wasm section" if finish > wasm.bytesize
        if id == 0 && wasm.byteslice(pos, SECTION.bytesize) == SECTION
          unless size >= SECTION.bytesize + 6 && (size - SECTION.bytesize) % 4 == 0 &&
                 wasm.byteslice(pos + SECTION.bytesize, 6) == "070701"
            raise "expected an aligned newc initramfs"
          end
          size += archive.bytesize
          result = wasm.byteslice(0, field)
          while size >= 128
            result << ((size & 127) | 128)
            size >>= 7
          end
          return result << size << wasm.byteslice(pos, finish - pos) << archive << wasm.byteslice(finish..)
        end
        pos = finish
      end
      raise "missing unkernel.initrd"
    end
  end
end
