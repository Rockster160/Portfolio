# == Schema Information
#
# Table name: game_templates
#
#  id            :bigint           not null, primary key
#  aliases       :jsonb            not null
#  auto_advance  :boolean          default(TRUE), not null
#  dice          :text
#  first_player  :integer          default("keep"), not null
#  name          :text             not null
#  order_notes   :text
#  phases        :jsonb            not null
#  score_presets :jsonb            not null
#  scoring       :integer          default("individual"), not null
#  setup_notes   :text
#  short_key     :text             not null
#  tags          :text             default([]), not null, is an Array
#  win           :integer          default("high"), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  user_id       :bigint           not null
#
class GameTemplate < ApplicationRecord
  SCORINGS = { individual: 0, teams: 1, table: 2 }.freeze
  WINS = { high: 0, low: 1, none: 2 }.freeze
  FIRST_PLAYERS = { keep: 0, rotate: 1, lowest_score: 2, highest_score: 3 }.freeze
  # "Swarm (each player x2)" - every player takes a turn through the steps,
  # twice around the table, before the next phase.
  EACH_PLAYER = /\((?:each|every)\s+player(?:\s*[x×]\s*(\d+))?\)/i
  COLOR = /#(\h{3,8})\b/
  MAX_SCORE_PRESETS = 6
  # Past four characters a label's QR code grows a size, so every game's label
  # stays the same size as a box's.
  SHORT_KEY_LENGTH = 4
  SHORT_KEY_MINOR_WORDS = %w[A AN AND AT BY FOR FROM IN OF ON OR THE TO VS WITH].to_set.freeze
  # "3 Assimilate" or "Assimilate 3" - an amount, and the name on its button.
  PRESET_AMOUNT_FIRST = /\A\+?(\d+)\s*(.*)\z/
  PRESET_AMOUNT_LAST = /\A(.*?)\s*\+?(\d+)\z/
  # The rules every play keeps its own copy of, under the same keys in its
  # settings.
  RULES = [:dice, :scoring, :win, :auto_advance, :phases, :first_player, :score_presets].freeze

  enum :scoring, SCORINGS, scopes: false
  enum :win, WINS, scopes: false
  enum :first_player, FIRST_PLAYERS, prefix: true, scopes: false

  belongs_to :user
  has_many :game_plays, dependent: :nullify
  # Photos for the setup notes, linked from the markdown by their blob path.
  has_many_attached :setup_images

  validates :name, presence: true
  validate :name_free_in_household
  validates :dice, format: { with: /\A\d*d\d+\z/i, message: "should look like 2d6 or d20" }, allow_blank: true

  # Hand-logged Game events are matched to a game by NAME. Renaming it must
  # not orphan the ones filed under the old name, so the old name becomes an
  # alias.
  before_save :keep_old_name_as_alias, if: -> { persisted? && will_save_change_to_name? }
  before_create :set_short_key
  after_update :carry_rules_to_plays, if: -> { saved_changes.keys.map(&:to_sym).intersect?(RULES) }

  # Every game a person can see and play: the ones saved by anybody in their
  # household, their own included.
  scope :shared_with, ->(user) { where(user_id: user.chore_household_user_ids) }

  scope :by_last_played, -> {
    left_joins(:game_plays).group(:id).order(Arel.sql("MAX(game_plays.started_at) DESC NULLS LAST"))
  }

  # Exact match only (case/whitespace normalized) - [[Mycelia / Mycelia Cards]]
  # must never fold together, so this never does fuzzy matching.
  def self.find_by_alias(user, raw_name)
    name = raw_name.to_s.strip
    return nil if name.blank?

    library = shared_with(user)
    library.find_by(name: name) ||
      library.detect { |t| Array(t.aliases).any? { |a| a.to_s.strip == name } }
  end

  # One phase per line, the same shape as a Timers dial:
  #   Emerge #E8A83E: Nodes Pulse, Springs Yield
  #   Swarm #D4644E (each player x2): 2, 1, 0
  # A color on a step is dropped - steps take their phase's color.
  def self.parse_phases(text)
    text.to_s.lines.map(&:strip).compact_blank.filter_map { |line|
      head, tail = line.split(":", 2)
      laps = [::Regexp.last_match(1).to_i, 1].max if head.match(EACH_PLAYER)
      head = head.sub(EACH_PLAYER, " ")
      color = "##{::Regexp.last_match(1).downcase}" if head.match(COLOR)
      head = head.sub(COLOR, " ")
      name = head.squish
      next if name.blank?

      steps = tail.to_s.split(",").map { |step| step.gsub(COLOR, " ").squish }.compact_blank
      { name: name, color: color, laps: laps, steps: steps }.compact
    }
  end

  def self.from_key(key)
    find_by!(short_key: key.to_s.upcase)
  end

  # What the game's QR label points at, stuck on its box. A random key rather
  # than the id, so a label doesn't give away how many games there are.
  def short_url
    "rdjn.me/g/#{short_key}"
  end

  # A key spelled from the name, so a label reads as the game it's on: the
  # four letters shared out evenly across its words, minor words skipped.
  # "FlameCraft" is FLCR, "Tea Dragon Society" TDSO, "Wingspan" WING. When
  # that's taken the split leans one way, then the fourth letter becomes a
  # digit, and a name with nothing usable in it gets random letters.
  def self.short_key_for(name)
    spellings = short_key_spellings(name)
    full = spellings.select { |key| key.length == SHORT_KEY_LENGTH }
    stem = spellings.first.to_s.first(SHORT_KEY_LENGTH - 1)
    numbered = stem.length == SHORT_KEY_LENGTH - 1 ? (2..9).map { |digit| "#{stem}#{digit}" } : []
    candidates = full + numbered
    taken = where(short_key: candidates).pluck(:short_key).to_set
    candidates.find { |key| taken.exclude?(key) } || random_short_key
  end

  # Best first. Four or more words is their initials; fewer share the letters
  # out, the most even split first and any extra letter going to the later
  # words. A single word is its first letters, then its first three with each
  # later letter in turn.
  def self.short_key_spellings(name)
    words = short_key_words(name)
    return [] if words.empty?
    return [words.first(SHORT_KEY_LENGTH).map(&:first).join] if words.length >= SHORT_KEY_LENGTH

    if words.one?
      word = words.first
      later = word.chars.drop(SHORT_KEY_LENGTH).map { |letter| word.first(SHORT_KEY_LENGTH - 1) + letter }
      return [word.first(SHORT_KEY_LENGTH), *later].uniq
    end

    total = [words.sum(&:length), SHORT_KEY_LENGTH].min
    splits = short_key_splits(words.map(&:length), total)
    splits = splits.sort_by { |counts| [counts.max - counts.min, counts] }
    splits.map { |counts| words.zip(counts).map { |word, count| word.first(count) }.join }.uniq
  end

  # "EmberLeaf" counts as two words. 0 and 1 are dropped as too easily read as
  # O and I.
  def self.short_key_words(name)
    words = I18n.transliterate(name.to_s).gsub(/(\p{Ll})(\p{Lu})/, "\\1 \\2")
    words = words.upcase.delete("'").scan(/[A-Z0-9]+/)
    significant = words.reject { |word| SHORT_KEY_MINOR_WORDS.include?(word) }
    words = significant if significant.any?
    words.map { |word| word.delete("01") }.compact_blank
  end

  # Every way to take `total` letters from words of these lengths, at least one
  # from each.
  def self.short_key_splits(lengths, total)
    return (total.between?(1, lengths.first) ? [[total]] : []) if lengths.one?

    most = [lengths.first, total - lengths.length + 1].min
    (1..most).flat_map { |count|
      short_key_splits(lengths.drop(1), total - count).map { |rest| [count, *rest] }
    }
  end

  def self.random_short_key
    loop {
      candidate = Array.new(4) { ::Spell::SHORT_KEY_CHARS.sample }.join
      break candidate unless exists?(short_key: candidate)
    }
  end

  def setup?
    setup_notes.present?
  end

  def setup_html(players: nil)
    notes_html(setup_notes, players) if setup?
  end

  # How turn order and the first player are decided, read while seating
  # everyone, before the table is set out.
  def order_html(players: nil)
    notes_html(order_notes, players) if order_notes.present?
  end

  # Notes that change with how many are playing, drawn for every count so the
  # setup screen can switch between them. Nil for notes that don't.
  def setup_html_by_players
    notes_html_by_players(setup_notes)
  end

  def order_html_by_players
    notes_html_by_players(order_notes)
  end

  # Both notes as written and as drawn, the keys a setup screen reads.
  def rendered_notes
    {
      setup_notes:           setup_notes,
      setup_html:            setup_html,
      setup_html_by_players: setup_html_by_players,
      order_notes:           order_notes,
      order_html:            order_html,
      order_html_by_players: order_html_by_players,
    }
  end

  # "3 Assimilate, 5 Bloom, 1" - the + Score sheet's buttons, each an amount
  # with an optional name. Older games stored bare numbers; both read back.
  def self.parse_score_presets(text)
    text.to_s.split(/[,\n]/).filter_map { |part|
      part = part.squish
      amount, label = (
        if (match = part.match(PRESET_AMOUNT_FIRST))
          [match[1], match[2]]
        elsif (match = part.match(PRESET_AMOUNT_LAST))
          [match[2], match[1]]
        end
      )
      next unless amount.to_i.positive?

      { amount: amount.to_i, label: label.presence }.compact
    }.uniq.first(MAX_SCORE_PRESETS)
  end

  # "Chill, #party, Competitive" - what a game is found by besides its name,
  # its mood among them. Lowercased so "Chill" and "chill" are one tag.
  def self.parse_tags(text)
    text.to_s.split(/[,\n]/).map { |tag| tag.squish.delete_prefix("#").downcase }.compact_blank.uniq
  end

  # Every word typed has to be somewhere in the name, an alias or a tag, so
  # "chill cards" narrows to the chill card games rather than adding to them.
  def matches?(query)
    words = query.to_s.downcase.split
    texts = [name, *Array(aliases), *Array(tags)].map { |text| text.to_s.downcase }
    words.all? { |word| texts.any? { |text| text.include?(word) } }
  end

  def tags_text
    Array(tags).join(", ")
  end

  def score_presets_text
    Array(score_presets).map { |preset|
      preset.is_a?(Hash) ? [preset["amount"], preset["label"]].compact.join(" ") : preset.to_s
    }.join(", ")
  end

  def phases_text
    Array(phases).map { |phase|
      laps = phase["laps"].to_i
      each_player = "(each player#{" x#{laps}" if laps > 1})" if laps.positive?
      head = [phase["name"], phase["color"], each_player].compact.join(" ")
      steps = Array(phase["steps"])
      steps.any? ? "#{head}: #{steps.join(", ")}" : head
    }.join("\n")
  end

  private

  # A rule changed on the game reaches every play of it, the one going and
  # the finished ones alike, so its history reads under the rules as they are.
  def carry_rules_to_plays
    rules = saved_changes.slice(*RULES.map(&:to_s)).transform_values(&:last)
    game_plays.find_each { |play| play.take_rules!(rules) }
  end

  def notes_html(notes, players)
    Markdown.new(GameNotes.render(notes, players: players), user: user).to_html
  end

  def notes_html_by_players(notes)
    return nil unless GameNotes.dynamic?(notes)

    GameNotes::PLAYER_COUNTS.index_with { |count| notes_html(notes, count) }
  end

  def set_short_key
    self.short_key ||= self.class.short_key_for(name)
  end

  # One library for the household, so one game by each name in it: a second
  # "Catan" would split its plays between two tiles.
  def name_free_in_household
    return if name.blank? || user.nil?

    taken = self.class.shared_with(user).where.not(id: id)
    taken = taken.where("LOWER(name) = ?", name.strip.downcase)
    errors.add(:name, :taken) if taken.exists?
  end

  def keep_old_name_as_alias
    old = name_in_database.to_s.strip
    return if old.blank? || old.casecmp?(name.to_s.strip)

    self.aliases = (Array(aliases) + [old]).uniq { |a| a.to_s.downcase }
  end
end
