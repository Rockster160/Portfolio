# The colors text takes on a calendar's color, worked out from that color so the text always
# reads. Events are drawn two ways: filled with the calendar's color, or lightly tinted with it
# over the light or dark page.
module AgendaInk
  module_function

  PAGE = { light: "#F3F7FF", dark: "#00102B" }.freeze
  # Going, waiting on an answer, and can't go.
  TONES = { going: "#4CAF50", waiting: "#FFB74D", declined: "#E57373" }.freeze
  # The strongest tint an event gets, hover included. Fainter ones are closer to the page, so
  # text that reads on this one reads on them.
  TINT = 0.4
  # What the calendars paint an event whose calendar has no usable color.
  UNKNOWN = "#888888".freeze

  # WCAG asks for 4.5. The rest covers rounding to a whole hex value.
  COUNT_CONTRAST = 4.8
  NAME_CONTRAST = 7
  # Above this luminance black contrasts more than white does.
  BRIGHT = 0.179
  CHANNEL_WEIGHTS = [0.2126, 0.7152, 0.0722].freeze

  # The order `for` lists its colors in, which agenda_renderer/ink.js reads them back by.
  NAMES = [
    :fill, :fill_going, :fill_waiting, :fill_declined,
    :light, :light_going, :light_waiting, :light_declined,
    :dark, :dark_going, :dark_waiting, :dark_declined
  ].freeze

  # Every color text needs on one calendar's events, as one string to send along with them.
  def for(color)
    base = usable(color)
    cache.fetch(base) {
      cache.clear if cache.size > 500
      cache[base] = palette(base).values_at(*NAMES).join(" ")
    }
  end

  def palette(color)
    base = usable(color)
    inks = { fill: on(base) }
    TONES.each { |name, tone| inks[:"fill_#{name}"] = readable(tone, base) }
    PAGE.each { |theme, page| inks.merge!(tinted(theme, blend(base, page, TINT), base)) }
    inks
  end

  # Black or white, whichever stands out more.
  def on(color)
    luminance(linear(usable(color))) > BRIGHT ? "#000000" : "#FFFFFF"
  end

  # `tone`, made only as much darker or lighter as it takes to read on `background`.
  def readable(tone, background, ratio: COUNT_CONTRAST)
    return tone if contrast(tone, background) >= ratio

    channels = linear(tone)
    own = luminance(channels)
    behind = luminance(linear(background))
    darker = [((behind + 0.05) / ratio) - 0.05, 0].max
    lighter = [((behind + 0.05) * ratio) - 0.05, 1].min
    needed = behind > BRIGHT ? darker : lighter
    return "#000000" if needed.zero?
    return to_hex(channels.map { |channel| channel * needed / own }) if needed <= own

    white = (needed - own) / (1 - own)
    to_hex(channels.map { |channel| channel + ((1 - channel) * white) })
  end

  def contrast(one, other)
    darker, lighter = [one, other].map { |color| luminance(linear(color)) }.sort
    (lighter + 0.05) / (darker + 0.05)
  end

  def blend(color, page, share)
    pairs = ColorGenerator.hex_to_rgb(color).zip(ColorGenerator.hex_to_rgb(page))
    ColorGenerator.rgb_to_hex(pairs.map { |top, under| (top * share) + (under * (1 - share)) })
  end

  def tinted(theme, background, base)
    inks = { theme => readable(base, background, ratio: NAME_CONTRAST) }
    TONES.each { |name, tone| inks[:"#{theme}_#{name}"] = readable(tone, background) }
    inks
  end

  def usable(color)
    ColorGenerator.conform_hex(color)
  rescue ColorGenerationError
    UNKNOWN
  end

  def cache
    Thread.current[:agenda_ink_cache] ||= {}
  end

  def luminance(channels)
    channels.zip(CHANNEL_WEIGHTS).sum { |channel, weight| channel * weight }
  end

  def linear(hex)
    ColorGenerator.hex_to_rgb(hex).map { |value|
      share = value / 255.0
      share <= 0.04045 ? share / 12.92 : ((share + 0.055) / 1.055)**2.4
    }
  end

  def to_hex(channels)
    shares = channels.map { |channel|
      channel <= 0.0031308 ? channel * 12.92 : (1.055 * (channel**(1 / 2.4))) - 0.055
    }
    ColorGenerator.rgb_to_hex(shares.map { |share| share * 255 })
  end
end
