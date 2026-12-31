# How much someone has in them today, kept as the `energy` reading. A level is
# a number, higher for more energy, so a dish's effort and the day's energy
# compare by distance. 0 and 4 are left free for a minimal and an extra high
# level: everything reads the levels from LEVELS, so adding one there is
# enough. Only today's counts, the day starting at the chore cutoff,
# so yesterday's slump doesn't carry into this morning. Nil means unset, and
# whatever reads it decides what unset means.
module Energy
  module_function

  KEY = :energy
  LEVELS = { 1 => :low, 2 => :medium, 3 => :high }.freeze
  # What a roll aims for when no energy is set: medium, with the levels either
  # side of it now and then.
  UNSET = 2
  # A check-in question by these words is read as the energy level.
  QUESTION_RX = /\b(energy|capacity)\b/i

  def current(user)
    key = ReadingKey.find_by(user: user, key: KEY)
    reading = key && Reading.where(reading_key: key).order(:last_seen_at).last
    return if reading.nil?
    return if reading.last_seen_at < ChoreDay.starts_at(ChoreDay.current(user), user)

    level(reading.value)
  end

  def set!(user, value)
    level = level(value)
    raise ArgumentError, "Energy is #{sentence}." if level.nil?

    Readings::Record.call(user, KEY, level)
    level
  end

  # A level from its number or its name ("extra high" is :extra_high), or nil.
  def level(value)
    return value.round if value.is_a?(Numeric) && LEVELS.key?(value.round)
    return value.to_i if value.to_s.match?(/\A-?\d+\z/) && LEVELS.key?(value.to_i)

    LEVELS.key(value.to_s.downcase.squish.tr(" -", "__").to_sym)
  end

  def level_name(value)
    LEVELS[level(value)]
  end

  def label(value)
    level_name(value)&.to_s&.humanize
  end

  # Every level, lowest first, for a screen to draw its choices from.
  def choices
    LEVELS.sort.map { |level, name| { level: level, name: name, label: label(level) } }
  end

  # "low, medium or high", for messages and Familiar descriptions.
  def sentence
    LEVELS.values.to_sentence(two_words_connector: " or ", last_word_connector: " or ")
  end

  # A scale answered on a check-in, its range split evenly between the levels.
  def from_scale(value, low, high)
    return if high.to_f <= low.to_f

    share = ((value.to_f - low.to_f) / (high.to_f - low.to_f)).clamp(0, 1)
    levels = LEVELS.keys.sort
    levels[[(share * levels.length).floor, levels.length - 1].min]
  end

  # An answered summons with an Energy or Capacity question on it sets today's
  # level, whichever check-in asked it: a scale split between the levels, or a
  # pick of one by name.
  def from_summons!(summons)
    return if summons.user.nil?

    response = summons.response.to_h.stringify_keys
    option = Array(summons.options).map { |opt| opt.to_h.stringify_keys }.find { |opt|
      opt["question"].to_s.match?(QUESTION_RX) && response[opt["question"]].present?
    }
    return if option.nil?

    answer = response[option["question"]]
    level = (
      if option["type"].to_s == "scale"
        from_scale(answer, option["min"] || 0, option["max"] || 10)
      else
        level(answer)
      end
    )
    set!(summons.user, level) if level
  end
end
