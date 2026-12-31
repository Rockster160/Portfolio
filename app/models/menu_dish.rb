# == Schema Information
#
# Table name: menu_dishes
#
#  id              :bigint           not null, primary key
#  course          :string           default("entree"), not null
#  effort          :integer          default(2), not null
#  ingredients     :text
#  meal_item       :text
#  meals           :text             default([]), not null, is an Array
#  name            :text             not null
#  side_groups     :jsonb            not null
#  sort_order      :integer          default(0), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  meal_builder_id :bigint
#  recipe_id       :integer
#  user_id         :bigint           not null
#

# One thing that can go on a plate: an entrée, a side, a dessert. Sides are
# dishes too, so one "Veggies" is reused by every entrée that lists it.
#
# `side_groups` is a list of groups of side ids. Every group applies, and each
# is "one of these": [[pilaf, veggies], [mashed, diced]] is (pilaf or veggies)
# and (mashed or diced potatoes).
class MenuDish < ApplicationRecord
  include Dispellable

  dispellable label: ->(dish) { "#{dish.name} on the menu" }, ignore: [:sort_order]

  COURSES = %i[entree side dessert drink].freeze
  MEALS = %i[breakfast lunch dinner snack].freeze

  belongs_to :user
  belongs_to :recipe, optional: true
  belongs_to :meal_builder, optional: true

  has_many :menu_meals, foreign_key: :dish_id, dependent: :destroy, inverse_of: :dish

  validates :name, presence: true
  validates :course, inclusion: { in: COURSES.map(&:to_s) }
  validates :effort, inclusion: { in: ->(_dish) { Energy::LEVELS.keys } }

  before_validation :tidy

  scope :ordered, -> { order(:sort_order, :id) }

  def course_sym = course.to_sym
  def entree? = course_sym == :entree

  # Every side id any of its groups offers.
  def side_ids
    side_groups.flatten.map(&:to_i).uniq
  end

  # The calories logged for it, from the Meals page item it's tied to.
  def builder_item
    return if meal_builder.nil? || meal_item.blank?

    meal_builder.items.find { |item| item[:name].to_s.casecmp?(meal_item) }
  end

  def calories
    builder_item&.dig(:cal).to_i.presence
  end

  # What it's made of: its recipe's ingredient lines, or the ones typed on it.
  def ingredient_lines
    return recipe.ingredients_list.grep_v(/\A#|:\z/) if recipe.present?

    ingredients.to_s.split("\n").filter_map { |line| line.squish.presence }
  end

  # Takes a side id out of every group, dropping a group left empty.
  def drop_side!(id)
    groups = side_groups.map { |group| group.map(&:to_i) - [id.to_i] }.reject(&:empty?)
    update!(side_groups: groups) if groups != side_groups
  end

  private

  def tidy
    self.name = name.to_s.squish
    said = Array(meals).map { |meal| meal.to_s.downcase }
    self.meals = said.select { |meal| MEALS.include?(meal.to_sym) }.uniq
    self.meals = entree? ? %w[dinner] : [] if meals.empty? && new_record?
    groups = Array(side_groups).map { |group| Array(group).map(&:to_i).select(&:positive?).uniq }
    self.side_groups = groups.reject(&:empty?)
    self.meal_item = meal_item.to_s.squish.presence
    self.meal_builder = nil if meal_item.nil?
  end
end
