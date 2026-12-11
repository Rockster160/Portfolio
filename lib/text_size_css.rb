# Ties every pixel font size in the compiled stylesheets to Text size, so nothing
# drawn on a Familiar page has to opt in one rule at a time.
#
# `font-size: 12px` becomes `font-size: calc(12px * var(--familiar-font-scale, 1))`,
# and the same for line heights and the size in a `font:` shorthand. Pages that
# never set the variable multiply by 1 and come out exactly as written. A size
# that's already a calc, clamp, em, rem or percentage is left alone: it either
# follows its parent, which is scaled, or was sized against something else on
# purpose, like the hearth's circles.
module TextSizeCss
  VARIABLE = "--familiar-font-scale".freeze
  # Bumped whenever the rewrite changes, so Sprockets compiles again instead of
  # serving what it cached under the old one.
  VERSION = "1".freeze

  SIZE = /(?<![\w-])(font-size|line-height)(\s*):(\s*)(\d*\.?\d+)px\b/
  SHORTHAND = /(?<![\w-])font(\s*):([^;{}]*?)(?<![\w.\/(-])(\d*\.?\d+)px\b/

  def self.call(input)
    { data: rewrite(input[:data]) }
  end

  def self.cache_key = [name, VERSION].freeze

  def self.rewrite(css)
    css = css.gsub(SIZE) {
      "#{$1}#{$2}:#{$3}#{scaled($4)}"
    }
    css.gsub(SHORTHAND) {
      "font#{$1}:#{$2}#{scaled($3)}"
    }
  end

  def self.scaled(pixels) = "calc(#{pixels}px * var(#{VARIABLE}, 1))"
end
