# == Schema Information
#
# Table name: menu_meals
#
#  id         :bigint           not null, primary key
#  date       :date             not null
#  energy     :integer
#  meal       :string           not null
#  side_ids   :integer          default([]), not null, is an Array
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  dish_id    :bigint
#  user_id    :bigint           not null
#

# A meal on the plan: one entrée and the sides rolled for it, on a day.
# `energy` is what it was rolled at, nil when none was set.
class MenuMeal < ApplicationRecord
  include Dispellable

  dispellable label: ->(row) { "#{row.meal.capitalize} on #{row.date.strftime("%a %b %-d")}" }

  belongs_to :user
  belongs_to :dish, class_name: "MenuDish", optional: true

  validates :meal, inclusion: { in: MenuDish::MEALS.map(&:to_s) }

  def meal_sym = meal.to_sym
end
