module LabelPrinter
  # The bytes a Phomemo M220 is sent for one 40×30mm label, worked out from what its own app sends
  # and checked against the printer. The device only streams them over Bluetooth and waits for the
  # page to finish, so everything about the printer's protocol lives here.
  module Job
    module_function

    HEAD_DOTS = 576
    # 30mm at 8 dots a millimeter.
    LINES = 240
    # The roll sits against the right of the head, and the sticker's edge is 2mm in from the
    # last dot: anything drawn in those dots lands on the backing.
    RIGHT_MARGIN_DOTS = 16

    LABELS_WITH_GAPS = "\x1F\x11\x0A".b
    # Together these make the printer pull the roll back to the gap before printing and feed the
    # finished sticker out past the tear bar afterwards. Without them a label prints wherever the
    # paper happens to be and stays inside.
    POSITIONED = "\x1F\x11\x21\x01".b
    RESET      = "\x1B\x40".b
    END_OF_PAGE = "\x1F\xF0\x05\x00".b
    FEED_OUT    = "\x1F\x11\x22".b

    def bytes(canvas)
      [
        LABELS_WITH_GAPS,
        POSITIONED,
        RESET,
        raster_header,
        bitmap(canvas),
        END_OF_PAGE,
        FEED_OUT,
      ].join
    end

    # GS v 0: the width in bytes, then the number of lines, both little-endian.
    def raster_header
      ["\x1D\x76\x30\x00".b, [HEAD_DOTS / 8, LINES].pack("v2")].join
    end

    # The card is drawn upright for reading, so it's turned a quarter clockwise: its top lands on
    # the machine's right, which is how the stickers come out to be read. One bit a dot, the
    # leftmost in the high bit, 1 for black.
    def bitmap(canvas)
      turned = canvas.rotate_right
      raise ArgumentError, "a label is #{LINES} lines at most" if turned.height > LINES

      row_bytes = HEAD_DOTS / 8
      left = HEAD_DOTS - RIGHT_MARGIN_DOTS - turned.width
      raise ArgumentError, "the label is wider than the sticker" if left.negative?

      bits = Array.new(row_bytes * LINES, 0)
      turned.height.times { |y|
        turned.width.times { |x|
          next unless dark?(turned[x, y])

          column = left + x
          bits[(y * row_bytes) + (column / 8)] |= 0x80 >> (column % 8)
        }
      }
      bits.pack("C*")
    end

    def dark?(color)
      ChunkyPNG::Color.a(color) > 127 && ChunkyPNG::Color.grayscale_teint(color) < 128
    end
  end
end
