# A site icon (`ti-…`) as an SVG of its own, for a place that has no icon font
# to draw it with: a hot link page, which loads no fonts, and the watch, which
# gets it as a PNG. The shape is read straight from the font the site draws
# them with, so it's the same icon.
module SiteIconSvg
  module_function

  FONT = Rails.root.join("app/assets/fonts/terminess-reg.ttf")
  # Where each icon's name points at its character, as the site's own
  # stylesheet maps them.
  NAMES = Rails.root.join("app/assets/stylesheets/config/terminess_font.scss")
  NAME = /\A[\w-]+\z/

  # The icon as a white shape on nothing, square, or nil for a name the font
  # doesn't have.
  def svg(name)
    code = codes[name.to_s]
    return if code.nil?

    @svgs ||= {}
    @svgs.fetch(name.to_s) { @svgs[name.to_s] = draw(font.glyph_for(code)) }
  end

  def known?(name)
    codes.key?(name.to_s)
  end

  def png(name, size: 96)
    shape = svg(name)
    SvgRaster.png(shape, width: size, height: size) if shape
  end

  def codes
    pairs = File.read(NAMES).scan(/\.ti\.(ti-[\w-]+):before \{ content: "\\(\h+)"/)
    @codes ||= pairs.to_h.transform_values { |hex| hex.to_i(16) }
  end

  def font
    @font ||= Font.new(File.binread(FONT))
  end

  # Square around the shape with a little room, flipped from the font's
  # upward y to the SVG's downward one.
  def draw(glyph)
    return if glyph.nil? || glyph[:path].blank?

    x_min, y_min, x_max, y_max = glyph[:box]
    side = [x_max - x_min, y_max - y_min].max * 1.1
    left = ((x_min + x_max) / 2.0) - (side / 2)
    top = -(((y_min + y_max) / 2.0) + (side / 2))
    box = [left, top, side, side].map { |number| number.round(1) }.join(" ")
    <<~SVG.squish
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="#{box}">
      <path fill="#fff" transform="scale(1,-1)" d="#{glyph[:path]}"/></svg>
    SVG
  end

  # Just enough of a TrueType font to find a character's outline: its tables,
  # the character map, and each glyph's points, simple or built from others.
  class Font
    ON_CURVE = 1
    X_SHORT = 2
    Y_SHORT = 4
    REPEAT = 8
    X_SAME = 16
    Y_SAME = 32
    WORDS = 1
    SCALE = 8
    MORE = 0x20
    XY_SCALE = 0x40
    TWO_BY_TWO = 0x80

    def initialize(bytes)
      @bytes = bytes
      @tables = (0...u16(4)).to_h { |index|
        at = 12 + (index * 16)
        [@bytes[at, 4], u32(at + 8)]
      }
      @long_loca = i16(@tables["head"] + 50) == 1
      @glyph_count = u16(@tables["maxp"] + 4)
    end

    # The outline as an SVG path, and its box, in the font's own units.
    def glyph_for(code)
      id = glyph_id(code)
      return if id.nil? || id.zero?

      contours = contours(id)
      points = contours.flatten(1)
      return if points.empty?

      xs = points.map(&:first)
      ys = points.pluck(1)
      { path: contours.map { |contour| path(contour) }.join, box: [xs.min, ys.min, xs.max, ys.max] }
    end

    private

    def u8(at) = @bytes.getbyte(at)
    def u16(at) = @bytes[at, 2].unpack1("n")
    def i16(at) = @bytes[at, 2].unpack1("s>")
    def u32(at) = @bytes[at, 4].unpack1("N")

    # The Unicode map, the full one where the font has it.
    def glyph_id(code)
      cmap = @tables["cmap"]
      subtables = (0...u16(cmap + 2)).map { |index|
        at = cmap + 4 + (index * 8)
        [u16(at), u16(at + 2), cmap + u32(at + 4)]
      }
      full = subtables.find { |platform, encoding, _| platform == 3 && encoding == 10 }
      return format12(full.last, code) if full && u16(full.last) == 12

      basic = subtables.find { |platform, encoding, _| platform == 3 && encoding == 1 }
      format4(basic.last, code) if basic
    end

    def format4(at, code)
      segments = u16(at + 6) / 2
      ends = at + 14
      starts = ends + (segments * 2) + 2
      deltas = starts + (segments * 2)
      ranges = deltas + (segments * 2)
      segment = (0...segments).find { |index| u16(ends + (index * 2)) >= code }
      return if segment.nil? || u16(starts + (segment * 2)) > code

      delta = u16(deltas + (segment * 2))
      range = u16(ranges + (segment * 2))
      return (code + delta) & 0xFFFF if range.zero?

      id = u16(ranges + (segment * 2) + range + ((code - u16(starts + (segment * 2))) * 2))
      id.zero? ? 0 : (id + delta) & 0xFFFF
    end

    def format12(at, code)
      (0...u32(at + 12)).each { |index|
        group = at + 16 + (index * 12)
        first = u32(group)
        return u32(group + 8) + (code - first) if code.between?(first, u32(group + 4))
      }
      nil
    end

    def glyph_at(id)
      loca = @tables["loca"]
      return if id >= @glyph_count

      from, to = (
        if @long_loca
          [u32(loca + (id * 4)), u32(loca + ((id + 1) * 4))]
        else
          [u16(loca + (id * 2)) * 2, u16(loca + ((id + 1) * 2)) * 2]
        end
      )
      @tables["glyf"] + from if to > from
    end

    # Each closed outline as [x, y, on_curve] points.
    def contours(id, depth=0)
      at = glyph_at(id)
      return [] if at.nil? || depth > 4

      count = i16(at)
      count.negative? ? composite(at + 10, depth) : simple(at + 10, count)
    end

    def simple(at, count)
      ends = (0...count).map { |index| u16(at + (index * 2)) }
      total = ends.empty? ? 0 : ends.last + 1
      at += (count * 2)
      at += 2 + u16(at)
      flags = []
      while flags.size < total
        flag = u8(at)
        at += 1
        flags << flag
        next unless flag.anybits?(REPEAT)

        u8(at).times { flags << flag }
        at += 1
      end
      xs, at = coordinates(at, flags, X_SHORT, X_SAME)
      ys, = coordinates(at, flags, Y_SHORT, Y_SAME)
      points = flags.each_with_index.map { |flag, index| [xs[index], ys[index], flag.anybits?(ON_CURVE)] }
      starts = [0] + ends[0...-1].map(&:succ)
      starts.zip(ends).map { |first, last| points[first..last] }
    end

    def coordinates(at, flags, short, same)
      value = 0
      values = flags.map { |flag|
        if flag.anybits?(short)
          step = u8(at)
          at += 1
          value += flag.nobits?(same) ? -step : step
        elsif flag.nobits?(same)
          value += i16(at)
          at += 2
        end
        value
      }
      [values, at]
    end

    # A glyph built from others, each placed and scaled.
    def composite(at, depth)
      contours = []
      loop do
        flags = u16(at)
        id = u16(at + 2)
        at += 4
        if flags.nobits?(WORDS)
          dx = @bytes[at, 1].unpack1("c")
          dy = @bytes[at + 1, 1].unpack1("c")
          at += 2
        else
          dx = i16(at)
          dy = i16(at + 2)
          at += 4
        end
        sx = sy = 1.0
        if flags.anybits?(SCALE)
          sx = sy = i16(at) / 16_384.0
          at += 2
        elsif flags.anybits?(XY_SCALE)
          sx = i16(at) / 16_384.0
          sy = i16(at + 2) / 16_384.0
          at += 4
        elsif flags.anybits?(TWO_BY_TWO)
          sx = i16(at) / 16_384.0
          sy = i16(at + 6) / 16_384.0
          at += 8
        end
        contours += contours(id, depth + 1).map { |contour|
          contour.map { |x, y, on| [(x * sx) + dx, (y * sy) + dy, on] }
        }
        break if flags.nobits?(MORE)
      end
      contours
    end

    # A TrueType outline: an off-curve point between two others is a control,
    # and two off-curve points in a row have an on-curve point between them.
    def path(points)
      return "" if points.size < 2

      start = points.index { |point| point[2] }
      if start.nil?
        first, last = points.first, points.last
        points = [[(first[0] + last[0]) / 2.0, (first[1] + last[1]) / 2.0, true]] + points
        start = 0
      end
      ring = points.rotate(start)
      out = ["M#{number(ring[0][0])} #{number(ring[0][1])}"]
      control = nil
      (ring.drop(1) + [ring[0]]).each { |x, y, on|
        if on
          out << (control ? "Q#{control}#{number(x)} #{number(y)}" : "L#{number(x)} #{number(y)}")
          control = nil
        elsif control
          cx, cy = control.split.map(&:to_f)
          out << "Q#{control}#{number((cx + x) / 2.0)} #{number((cy + y) / 2.0)}"
          control = "#{number(x)} #{number(y)} "
        else
          control = "#{number(x)} #{number(y)} "
        end
      }
      "#{out.join}Z"
    end

    def number(value)
      value.round(1).to_s.delete_suffix(".0")
    end
  end
end
