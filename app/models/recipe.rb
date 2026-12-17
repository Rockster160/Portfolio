# == Schema Information
#
# Table name: recipes
#
#  id           :integer          not null, primary key
#  cook_time    :string
#  description  :text
#  friendly_url :string
#  ingredients  :text
#  instructions :text
#  kitchen_of   :string
#  notes        :text
#  prep_time    :string
#  public       :boolean
#  servings     :string
#  tags         :text             default([]), not null, is an Array
#  timers       :text
#  title        :string
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  user_id      :integer
#

class Recipe < ApplicationRecord
  # One timer per line of `timers`, like "Detroit Deep Dish: 425° 15m". The
  # name is what the running timer is called, and the recipe's title when the
  # line has none. The temperature is shown beside the time, nothing more.
  Timer = Data.define(:name, :seconds, :temperature) {
    def duration = Recipe.short_duration(seconds)
    def reminder = [temperature, duration].compact.join("-")
  }

  DURATION_RX = /
    (\d{1,4})\s*
    (#{Regexp.union(Familiar::Timers::UNIT_SECONDS.keys.sort_by { |unit| -unit.length })})
    (?![a-z])
  /ix
  # "425°", "425º F", "375˚F", "375℉", "400F", "200°C". A bare number is never a
  # temperature, so "2 eggs" stays in the name.
  TEMPERATURE_RX = /(\d{2,3})\s*(?:[°º˚]\s*([FC])?|([FC℉℃]))(?![a-z])/i
  # A markdown table row, `| a | b |`, and the `|---|` line under a header.
  TABLE_ROW_RX = /\A\|(.*)\|\z/
  TABLE_RULE_RX = /\A\|[\s\-:|]+\|\z/
  # A row pasted from a spreadsheet: cells with tabs between them.
  TAB_ROW_RX = /\S\t+\S/
  BULLET_RX = /\A[*•-]\s*(?=\S)/
  # "1. Mash", "2) Stir", or a "3." on a line of its own with the step below.
  NUMBER_RX = /\A\d+[.)](?:\s+|\z)/
  # What separates the parts of a line, trimmed off the ends of the name.
  SEPARATORS_RX = /\A[\s:|,·•–—-]+|[\s:|,·•–—-]+\z/

  belongs_to :user, optional: true

  has_many :recipe_shares, dependent: :destroy
  has_many :recipe_favorites, dependent: :destroy

  has_many :shared_users, through: :shares, source: :shared_to
  has_many :favorited_by_users, through: :favorites, source: :favorited_by

  before_save :set_friendly_url
  after_commit :refresh_kitchens

  # Public recipes, the person's own, ones shared with them, and everyone's in
  # their household.
  scope :viewable, lambda { |current_user=nil|
    scopes = [
      "(recipes.public IS true)",
      "(recipes.user_id = :user_id)",
      "(recipe_shares.shared_to_id = :user_id)",
    ]
    household_id = current_user.try(:chore_household_id)
    household = "SELECT id FROM users WHERE chore_household_id = :household_id"
    scopes << "(recipes.user_id IN (#{household}))" if household_id
    scope = includes(:recipe_shares).references(:recipe_shares)
    scope.where(scopes.join(" OR "), user_id: current_user.try(:id), household_id: household_id)
  }

  # The instructions as the kitchen tablet shows them: headings, tables, and
  # steps each with any tips under it.
  #
  # Each line is a step, with or without a bullet in front, and a `>` line or
  # one wholly in parentheses is a tip on the step above it. Written as
  # numbered steps, a step runs on until the next number, so the lines and
  # bullets under "2." are its own. Lines written `| a | b |`, or with tabs
  # between cells, make a table; its first row is the header under a `|---|`
  # line, or when it's the only row without a number in it. A `#` line is a
  # heading, and so is the line right above a table, `===== Brownies =====`,
  # a short line in capitals, up to three capitalized words like "Nutrition
  # Facts", or a short line standing alone between blank lines, like "Frosting".
  # Three or more short lines right under a heading are a plain list, like
  # the numbers under "Nutrition Facts".
  def instruction_blocks
    lines = instructions.to_s.gsub("\r", "").strip.split("\n").map(&:strip)
    numbered = lines.any? { |line| line.match?(NUMBER_RX) }
    listing = false
    blocks = lines.each_with_index.with_object([]) { |(line, index), list|
      if line.empty?
        listing = false
        next
      end

      before = index.positive? ? lines[index - 1] : ""
      after = lines[index + 1].to_s
      if listing
        list.last[:lines] << line
      elsif table_row?(line)
        add_table_row(list, line, continues: table_row?(before))
      elsif (heading = line[/\A#+\s*(.+)/, 1] || line[/\A[=-]{3,}\s*(.+?)\s*[=-]{3,}\z/, 1])
        list << { heading: heading.strip }
        listing = start_list(list, lines, index)
      elsif heading_line?(line, alone: before.empty? && after.empty? && index < lines.length - 1)
        list << { heading: line }
        listing = start_list(list, lines, index)
      elsif (tip = line[/\A>\s*(.*)/, 1] || line[/\A(\(.+\))\z/, 1])
        add_tip(list, tip.strip)
      elsif table_row?(after) && !line.match?(BULLET_RX) && !line.match?(NUMBER_RX)
        list << { heading: line.delete_suffix(":") }
      elsif numbered && line.match?(NUMBER_RX)
        list << { step: line.sub(NUMBER_RX, "").presence, tips: [], open: true }
      elsif numbered && list.last&.dig(:open) && line.match?(BULLET_RX)
        add_tip(list, line.sub(BULLET_RX, ""))
      elsif numbered && list.last&.dig(:open) && list.last[:tips].any?
        list.last[:tips][-1] = "#{list.last[:tips].last} #{line}"
      elsif numbered && list.last&.dig(:open)
        list.last[:step] = [list.last[:step], line].compact.join(" ")
      else
        list << { step: line.sub(BULLET_RX, ""), tips: [] }
      end
    }
    blocks.each { |block|
      block.delete(:open)
      label_table(block) if block.key?(:rows)
    }
  end

  # The ingredients as the kitchen tablet shows them: the items, and the
  # headings that group them, written `### Sauce` or as a short line ending in
  # a colon, like "Glaze:".
  def ingredient_blocks
    ingredients.to_s.gsub("\r", "").split("\n").filter_map { |raw|
      line = raw.strip
      next if line.empty?

      heading = line[/\A#+\s*(.+)/, 1] || (line.length <= 40 && line[/\A(.+):\z/, 1])
      heading ? { heading: heading.strip } : { item: line.sub(BULLET_RX, "") }
    }
  end

  # A label's temperature taken out of it: "Nuggets 400°" is ["Nuggets", "400°"].
  # Fahrenheit goes unmarked, Celsius keeps its C. Nil when there's none.
  def self.split_temperature(text)
    temperature = nil
    rest = text.to_s.sub(TEMPERATURE_RX) {
      scale = (Regexp.last_match(2) || Regexp.last_match(3)).to_s.upcase.tr("℉℃", "FC")
      temperature = "#{Regexp.last_match(1)}°#{scale unless scale == "F"}"
      " "
    }
    [rest.squish.gsub(SEPARATORS_RX, ""), temperature]
  end

  def self.short_duration(seconds)
    hours, rest = seconds.to_i.divmod(3600)
    minutes, secs = rest.divmod(60)
    [
      ("#{hours}h" if hours.positive?),
      ("#{minutes}m" if minutes.positive?),
      ("#{secs}s" if secs.positive?),
    ].compact.join
  end

  # The rows "+ Recipe" adds to a kitchen card, one per timer, like "Detroit
  # Deep Dish: 425°-15m". They're a starting point the card's text is edited from.
  def card_lines
    timer_list.map { |timer| "#{timer.name}: #{timer.reminder}" }
  end

  # Other words the recipe comes up for in search, like "salmon" on a side
  # that's served with it, as the comma-separated text the form edits.
  def tag_list = tags.join(", ")

  def tag_list=(value)
    self.tags = ::GroupTaggable.normalize(value)
  end

  def timer_list
    timers.to_s.lines.filter_map { |line| parse_timer(line) }
  end

  def ingredients_list
    ingredients.to_s.split("\n").map { |ingredient| ingredient.squish.presence }.compact
  end

  def export_to_list(list)
    items = ingredients_list.map { |ingredient| { name: "#{ingredient} (#{title})" } }
    list.add_items(items)
  end

  def to_param
    friendly_url || id
  end

  private

  # A kitchen shows the household's recipes tagged for it, so a change to one
  # that is, or was until now, redraws the household's kitchen screens.
  def refresh_kitchens
    return if user.nil?

    was = saved_changes.key?("tags") ? saved_changes["tags"].first : tags
    return unless KitchenBoard.kitchen_tagged?(tags) || KitchenBoard.kitchen_tagged?(was)

    KitchenBoard.changed!(KitchenSend.kitchens_for(user).pluck(:user_id))
  end

  # A line that names what comes after it rather than saying what to do.
  def heading_line?(line, alone:)
    return false if line.length > 40 || line.match?(/[.!?:)]\z/) || line.match?(NUMBER_RX)
    return false if line.match?(BULLET_RX) || line.match?(%r{\A[>|(#]|://})
    return true if alone
    return true if line.match?(/[A-Z]{2}/) && line == line.upcase

    words = line.split
    words.length <= 3 && !line.match?(/\d/) && words.all? { |word| word.match?(/\A[A-Z]/) }
  end

  # After a heading, three or more short lines up to the next blank line, none
  # of them a sentence, are a plain list; true when one was started.
  def start_list(blocks, lines, index)
    run = lines[(index + 1)..].take_while(&:present?)
    return false if run.length < 3
    return false unless run.all? { |line| line.length <= 25 && !line.match?(/[.!?]\z/) }

    blocks << { lines: [] }
    true
  end

  def table_row?(line)
    line.match?(TABLE_ROW_RX) || line.match?(TAB_ROW_RX)
  end

  # Adds a table line to the table it continues, or starts one. A `|---|` line
  # under the first row makes that row the header.
  def add_table_row(blocks, line, continues:)
    table = blocks.last if continues && blocks.last&.key?(:rows)
    blocks << (table = { rows: [], header: nil }) if table.nil?
    if line.match?(TABLE_RULE_RX)
      table[:header] = true if table[:rows].length == 1
      return
    end

    cells = (row = line[TABLE_ROW_RX, 1]) ? row.split("|") : line.split(/\t+/)
    table[:rows] << cells.map(&:strip)
  end

  # A table with no `|---|` line still has a header when its first row is the
  # only one without a number: "Doneness | Temperature" over rows of degrees.
  def label_table(table)
    return unless table[:header].nil?

    first, *rest = table[:rows]
    numberless = ->(row) { row.none? { |cell| cell.match?(/\d/) } }
    table[:header] = rest.any? && numberless.call(first) && rest.none?(&numberless)
  end

  # A tip goes under the step above it, or stands alone before any step.
  def add_tip(blocks, tip)
    blocks << { step: nil, tips: [] } unless blocks.last&.key?(:tips)
    blocks.last[:tips] << tip if tip.present?
  end

  def parse_timer(line)
    seconds = 0
    text = line.squish.gsub(DURATION_RX) {
      unit = Familiar::Timers::UNIT_SECONDS.fetch(Regexp.last_match(2).downcase)
      seconds += Regexp.last_match(1).to_i * unit
      " "
    }
    return if seconds.zero?

    text, temperature = self.class.split_temperature(text)
    name = text.presence || title
    Timer.new(
      name:        name,
      seconds:     seconds.clamp(1, Familiar::Timers::MAX_SECONDS),
      temperature: temperature,
    )
  end

  def set_friendly_url
    try_url = title.to_s.parameterize.first(50)
    iteration = nil

    self.friendly_url = loop do
      iteration_url = [try_url, iteration].compact.join("-")
      break iteration_url if self.class.where(friendly_url: iteration_url).where.not(id: id).none?

      iteration ||= 1
      iteration += 1
    end
  end
end
