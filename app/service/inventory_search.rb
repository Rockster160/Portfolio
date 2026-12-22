# What the Inventory app's search box finds.
#
# Every word typed has to appear somewhere on the row (its name, notes,
# description or the path it sits on) and at least one of them has to be about
# the THING itself, so "garage nails" finds the nails in the garage while
# "garage" alone finds the garage rather than all four hundred things in it.
#
# Words are matched as fragments with a trailing plural dropped, so "nail",
# "nails" and "nai" all find "Finishing Nails". The handle printed on a label
# (with or without its `#`) finds that box. When nothing matches at all, the
# names closest in spelling come back marked `near`, so a typo gets an answer
# that says it is a guess instead of an empty page.
class InventorySearch
  LIMIT = 60

  # Shorter than this a typo cannot be told apart from a different word: rows
  # called "AA", "C" and "D" are one edit from each other and half the alphabet.
  FUZZY_FLOOR = 4
  FUZZY_TOLERANCE = 0.34
  NEAR_LIMIT = 5

  HANDLE_RX = /\A[A-Z2-9]{4,7}\z/

  Result = Struct.new(:boxes, :total, :near, keyword_init: true)

  def self.call(...)
    new(...).call
  end

  def initialize(user:, query:, within: nil, limit: LIMIT)
    @user   = user
    @query  = query.to_s.squish
    @within = within.presence
    @limit  = limit
  end

  def call
    words = terms
    return Result.new(boxes: [], total: 0, near: false) if words.empty?

    found = rank(matching(words), words)
    found = [handled, *found].compact.uniq if handled
    return Result.new(boxes: found.first(@limit), total: found.length, near: false) if found.any?

    near = nearest(words)
    Result.new(boxes: near, total: near.length, near: near.any?)
  end

  private

  def scope
    boxes = @user.inventory_boxes.with_photos.includes(:user)
    boxes = boxes.within(@within) if @within
    boxes
  end

  # Fragments as typed, lowercased, with a leading `#` and stray punctuation
  # dropped and a trailing plural taken off, so the stem matches both forms.
  def terms
    @query.downcase.split(/\s+/).filter_map { |word|
      word = word.delete_prefix("#").gsub(/\A[^[:alnum:]]+|[^[:alnum:]]+\z/, "")
      next if word.blank?

      word.length >= FUZZY_FLOOR ? word.singularize : word
    }.uniq
  end

  def matching(words)
    thing = "LOWER(name || ' ' || COALESCE(notes, '') || ' ' || COALESCE(description, ''))"
    anywhere = "(#{thing} || ' ' || LOWER(COALESCE(hierarchy, '')))"

    found = scope
    words.each { |word|
      found = found.where("#{anywhere} LIKE ?", like(word))
    }
    about_thing = words.map { "#{thing} LIKE ?" }.join(" OR ")
    found.where(about_thing, *words.map { |word| like(word) }).to_a
  end

  def like(word)
    "%#{::ActiveRecord::Base.sanitize_sql_like(word)}%"
  end

  # The row whose name IS what was typed first, then names that start with it,
  # then names holding every word, then rows found through notes or the path.
  # Inside a tier the shorter name wins: "nail" is most of "Nails" and a sliver
  # of "Nail Gun Battery Charger", and the short one is ABOUT the thing.
  def rank(boxes, words)
    phrase = @query.downcase.delete_prefix("#")
    boxes.sort_by { |box|
      name = box.name.to_s.downcase
      tier = (
        if name == phrase || name.singularize == phrase.singularize
          0
        elsif name.start_with?(words.first)
          1
        elsif words.all? { |word| name.include?(word) }
          2
        elsif words.any? { |word| name.include?(word) }
          3
        else
          4
        end
      )
      [tier, name.length, box.hierarchy.to_s.downcase]
    }
  end

  def handled
    return @handled if defined?(@handled)

    key = @query.delete_prefix("#").upcase.tr("01", "OI")
    @handled = (scope.find_by(param_key: key) if key.match?(HANDLE_RX))
  end

  # Names within a few edits of what was typed, compared whole and word by
  # word, so "hamer" finds "Claw Hammer".
  def nearest(words)
    phrase = words.join(" ")
    return [] if phrase.length < FUZZY_FLOOR

    allowed = [(phrase.length * FUZZY_TOLERANCE).round, 1].max
    scored = scope.to_a.filter_map { |box|
      name = box.name.to_s.downcase
      gap = [name, *name.split(/[^[:alnum:]]+/)].map { |part| distance(part, phrase) }.min
      [box, gap] if gap <= allowed
    }
    scored.sort_by { |box, gap| [gap, box.name.to_s.length] }.first(NEAR_LIMIT).map(&:first)
  end

  def distance(a, b)
    ::Familiar::TalentContext.levenshtein(a, b)
  end
end
