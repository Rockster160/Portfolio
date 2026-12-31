# == Schema Information
#
# Table name: menu_ingredients
#
#  id         :bigint           not null, primary key
#  assume     :string           not null
#  name       :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

# How an ingredient the Stock pages don't track is counted. `always` is on hand
# (salt, onions bought by the sack), `never` is needed until a stock page says
# it's there (saffron, pine nuts). Ingredients with no mark go by whether
# they're fresh. A mark covers every ingredient with all of its words, so
# "salt" covers "kosher salt", and the mark with the most words wins.
class MenuIngredient < ApplicationRecord
  include Dispellable

  dispellable label: ->(mark) {
    mark.assume_sym == :always ? "#{mark.name} always on hand" : "#{mark.name} never assumed on hand"
  }

  ASSUMES = %i[always never].freeze

  belongs_to :user

  validates :name, presence: true
  validates :assume, inclusion: { in: ASSUMES.map(&:to_s) }

  before_validation { self.name = name.to_s.squish }

  def assume_sym = assume.to_sym
  def words = Menu::Ingredients.words(name)
end
