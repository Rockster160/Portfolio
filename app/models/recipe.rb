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
  # What separates the parts of a line, trimmed off the ends of the name.
  SEPARATORS_RX = /\A[\s:|,·•–—-]+|[\s:|,·•–—-]+\z/

  belongs_to :user, optional: true

  has_many :recipe_shares, dependent: :destroy
  has_many :recipe_favorites, dependent: :destroy

  has_many :shared_users, through: :shares, source: :shared_to
  has_many :favorited_by_users, through: :favorites, source: :favorited_by

  before_save :set_friendly_url

  scope :viewable, lambda { |current_user=nil|
    scopes = [
      "(recipes.public IS true)",
      "(recipes.user_id = :user_id)",
      "(recipe_shares.shared_to_id = :user_id)",
    ]
    includes(:recipe_shares).references(:recipe_shares)
      .where(scopes.join(" OR "), user_id: current_user.try(:id))
  }

  # The instructions as the kitchen tablet shows them: headings, and numbered
  # steps each with any tips written under it. Each line is a step, with or
  # without a bullet or number in front; a `>` line is a tip on the step above
  # it. A `#` line is a heading, and so is a short line with no full stop that
  # stands alone between blank lines, like "Frosting".
  def instruction_blocks
    lines = instructions.to_s.gsub("\r", "").strip.split("\n").map(&:strip)
    lines.each_with_index.with_object([]) { |(line, index), blocks|
      next if line.empty?

      alone = (index.zero? || lines[index - 1].empty?) && lines[index + 1].to_s.empty?
      if (heading = line[/\A#+\s*(.+)/, 1])
        blocks << { heading: heading.strip }
      elsif (tip = line[/\A>\s*(.*)/, 1])
        blocks << { step: nil, tips: [] } unless blocks.last&.key?(:tips)
        blocks.last[:tips] << tip.strip if tip.present?
      elsif alone && index < lines.length - 1 && line.length <= 40 && !line.match?(/[.!?:)]\z/)
        blocks << { heading: line }
      else
        blocks << { step: line.sub(/\A(?:[*-]|\d+[.)])\s+/, ""), tips: [] }
      end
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
