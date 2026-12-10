# == Schema Information
#
# Table name: meal_builders
#
#  id                 :bigint           not null, primary key
#  icon               :string
#  icon_color         :string
#  icon_png           :binary
#  items              :jsonb            not null
#  name               :text             not null
#  parameterized_name :text             not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  user_id            :bigint           not null
#
class MealBuilder < ApplicationRecord
  include HomeScreenIcon

  self.favicon_dir = "/meal_builder_favicon"
  self.favicon_color = "#0059FD"

  belongs_to :user

  validates :name, :parameterized_name, presence: true

  before_validation -> { self.parameterized_name = name.parameterize }

  json_attributes :items

  def to_param
    parameterized_name
  end

  # What the text rows don't hold (an alias, a description, a meal's parts)
  # stays with the item of the same name, so editing the rows keeps them.
  KEPT_FROM_TEXT = [:alias, :description, :parts].freeze

  # Counts under one read as the fraction a person would write.
  FRACTIONS = {
    1/2r => "½",
    1/3r => "⅓",
    2/3r => "⅔",
    1/4r => "¼",
    3/4r => "¾",
    1/5r => "⅕",
    2/5r => "⅖",
    3/5r => "⅗",
    4/5r => "⅘",
    1/6r => "⅙",
    5/6r => "⅚",
    1/8r => "⅛",
    3/8r => "⅜",
    5/8r => "⅝",
    7/8r => "⅞",
  }.freeze

  def items=(items_list)
    return super unless items_list.is_a?(String) # rubocop:disable Lint/ReturnInVoidContext

    before = Array(items).index_by { |item| item[:name].to_s.squish.downcase }
    self.items = items_list.split(/\r?\n\r?/).map { |line|
      match = line.match(/^(?<category>[^ ]+)?\s+(?<name>[^()]+)\s*(?:\((?<cal>\d+)\))?\s*(?<img>[^|]*?)(?:\|\s*(?<tag>.*?))?$/)

      next unless match

      name = match[:name].squish
      kept = before[name.downcase].to_h.slice(*KEPT_FROM_TEXT).compact_blank
      {
        category: match[:category].presence || "Food",
        name:     name,
        cal:      match[:cal].to_i,
        img:      match[:img],
        tag:      match[:tag],
      }.merge(kept)
    }.compact
  end

  # How an amount of something reads in a log: "Salami x8" for more than
  # one, "Cashews ¼" for less, and the name alone for exactly one.
  def self.serving(name, count)
    name = name.to_s.squish
    count = count.to_f
    return name if count <= 0 || count == 1
    return "#{name} x#{count.round(2).to_s.delete_suffix(".0")}" if count > 1

    fraction = count.rationalize(1/100r)
    "#{name} #{FRACTIONS[fraction] || "#{fraction.numerator}/#{fraction.denominator}"}"
  end

  # A meal saved on any of their builders, named this or aliased so, in any
  # case. Nil when none is.
  def self.meal_named(name)
    said = name.to_s.squish.downcase
    return if said.empty?

    order(:id).flat_map(&:items).find { |item|
      item[:parts].present? && [item[:name], item[:alias]].any? { |n| n.to_s.squish.downcase == said }
    }
  end

  # Saves several things had together as one meal, its calories their total.
  # Saving a meal again under its name replaces its parts; a plain item
  # already holding the name is left alone. Returns whether the meal is here.
  def save_meal!(category:, name:, parts:) # rubocop:disable Naming/PredicateMethod
    name = name.to_s.squish
    parts = Array(parts).filter_map { |part|
      part = part.to_h.with_indifferent_access
      part_name = (part[:name] || part[:label]).to_s.squish
      { name: part_name, cal: (part[:cal] || part[:calories]).to_i } if part_name.present?
    }
    return false if name.blank? || parts.empty?

    at = items.index { |item| item[:name].to_s.casecmp?(name) }
    return false if at && items[at][:parts].blank?

    meal = {
      category: category.to_s.squish.capitalize.presence || "Food",
      name:     name,
      cal:      parts.sum { |part| part[:cal] },
      parts:    parts,
    }
    listed = items.dup
    if at
      listed[at] = items[at].merge(meal.except(:name))
    else
      listed << meal.merge(img: emoji_for(name), tag: "")
    end
    update!(items: listed)
    true
  end

  # The builder a logged thing of `category` belongs on: the one named for it
  # (a Drink builder for drinks), else Food, else whichever came first.
  def self.for_category(category)
    builders = order(:id).to_a
    builders.detect { |b| b.name.casecmp?(category.to_s) } ||
      builders.detect { |b| b.name.casecmp?("Food") } ||
      builders.first
  end

  # One more thing to pick. A name already on it, in any case, is left as it
  # is rather than listed twice. Returns whether it is on the builder now.
  def add_item!(category:, name:, cal:)
    name, cal = single_serving(name.to_s.squish, cal)
    return false if name.blank?
    return true if items.any? { |item| item[:name].to_s.casecmp?(name) }

    item = { category: category.to_s.squish.capitalize.presence || "Food", name: name, cal: cal.to_i, img: emoji_for(name), tag: "" }
    update!(items: items + [item])
    true
  end

  def listify_items
    items.map { |item|
      [
        item[:category],
        item[:name],
        "(#{item[:cal].to_s.squish})",
        item[:img],
        item[:tag].present? ? " | #{item[:tag]}" : nil,
      ].map { |part| part.to_s.squish }.compact_blank.join(" ")
    }.join("\n")
  end

  # One thing logged several at once - "Sausage Roll x5", "2x Taco" - with the
  # calories for all of them. An item here is one serving, so the count comes
  # off the name and out of the calories. A plate listing its parts ("Egg x3,
  # Toast x2") is one meal however many of each went on it, and stays whole.
  MULTIPLIER_RX = /\A(?:(?<lead>\d+)\s*[x×]\s+(?<name>.+)|(?<name>.+?)\s*[x×]\s*(?<trail>\d+))\z/i

  private

  def single_serving(name, cal)
    match = name.match(MULTIPLIER_RX) unless name.match?(/[,+&]| and /i)
    count = (match && (match[:lead] || match[:trail])).to_i
    return [name, cal] if count < 2

    [match[:name].squish, (cal.to_f / count).round]
  end

  # An emoji, not a Tabler class name or an uploaded icon - the builder draws
  # all three, but a guess made from the name alone is best as the glyph.
  def emoji_for(name)
    values = ::IconPool.search(name, limit: 10).pluck(:c)
    values.find { |value| value.present? && !value.start_with?("ti-", "data:") }.to_s
  end
end
