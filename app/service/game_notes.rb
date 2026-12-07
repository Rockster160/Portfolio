# A game's setup and player-order notes, which can change with how many are
# playing. They're Liquid, plus an inline ternary Liquid has no form for:
#
#   Draw {{ players > 2 ? 5 : 4 }} cards
#   {% if players == 2 %}Remove the purple tiles{% endif %}
#
# A ternary becomes the `if` it stands for before Liquid sees the text, so the
# condition is anything an `if` takes. A branch that's a number, a quoted
# string or an expression on `players` is a value; anything else is the words
# as written. Notes that won't render come back unchanged, so a mistake shows
# as the raw text rather than a blank screen.
module GameNotes
  module_function

  # The counts a setup screen offers, each rendered ahead of time so changing
  # it works without a connection.
  PLAYER_COUNTS = (1..8)
  RENDER_LENGTH_LIMIT = 20_000
  RENDER_SCORE_LIMIT = 100_000
  OUTPUT = /\{\{-?(.*?)-?\}\}/m
  USES_PLAYERS = /\{[{%][^}]*\bplayers\b/
  QUOTES = ["\"", "'"].freeze
  VALUE = /\A(?:-?\d+(?:\.\d+)?|"[^"]*"|'[^']*'|players\b.*)\z/m

  def dynamic?(text)
    text.to_s.match?(USES_PLAYERS)
  end

  def render(text, players:)
    text = text.to_s
    return text unless text.match?(/\{\{|\{%/)

    template = Liquid::Template.parse(liquid(text), error_mode: :lax)
    template.resource_limits.render_length_limit = RENDER_LENGTH_LIMIT
    template.resource_limits.render_score_limit = RENDER_SCORE_LIMIT
    template.render({ "players" => players.to_i }, strict_variables: false, strict_filters: false)
  rescue StandardError
    text
  end

  def liquid(text)
    text.gsub(OUTPUT) { |output|
      ternary(::Regexp.last_match(1).strip) || output
    }
  end

  def ternary(expression)
    question = top_level_index(expression, "?")
    return nil unless question

    rest = expression[(question + 1)..]
    colon = matching_colon(rest)
    return nil unless colon

    condition = expression[0...question].strip.gsub("&&", " and ").gsub("||", " or ")
    yes = rest[0...colon].strip
    no = rest[(colon + 1)..].strip
    "{% if #{condition} %}#{branch(yes)}{% else %}#{branch(no)}{% endif %}"
  end

  def branch(part)
    ternary(part) || (part.match?(VALUE) ? "{{ #{part} }}" : part)
  end

  # The first `?` that isn't inside quotes.
  def top_level_index(text, char)
    quote = nil
    text.each_char.with_index { |c, index|
      if quote
        quote = nil if c == quote
      elsif QUOTES.include?(c)
        quote = c
      elsif c == char
        return index
      end
    }
    nil
  end

  # The `:` that closes this ternary, stepping over any nested in its yes
  # branch.
  def matching_colon(text)
    depth = 0
    quote = nil
    text.each_char.with_index { |c, index|
      if quote
        quote = nil if c == quote
      elsif QUOTES.include?(c)
        quote = c
      elsif c == "?"
        depth += 1
      elsif c == ":"
        return index if depth.zero?

        depth -= 1
      end
    }
    nil
  end
end
