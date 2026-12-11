# == Schema Information
#
# Table name: tomes
#
#  id         :bigint           not null, primary key
#  collapsed  :boolean          default(FALSE)
#  name       :text             not null
#  sort_order :integer
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  parent_id  :bigint
#  user_id    :bigint           not null
#
class Tome < ApplicationRecord
  include Orderable

  belongs_to :user
  belongs_to :parent, class_name: "Tome", optional: true
  has_many :children, class_name: "Tome", foreign_key: :parent_id, dependent: :destroy, inverse_of: :parent
  has_many :spells, dependent: :nullify
  has_many :active_spells, -> { where(archived_at: nil) }, class_name: "Spell"

  orderable sort_order: :desc, scope: ->(tome) {
    tome.parent ? tome.parent.children : tome.user.tomes.where(parent_id: nil)
  }

  validates :name, presence: true

  scope :roots, -> { where(parent_id: nil) }

  def contents
    (children.ordered + spells.order(sort_order: :desc)).sort_by { |item| -(item.sort_order || 0) }
  end

  def ancestor_ids
    ids = []
    current = parent
    while current
      ids << current.id
      current = current.parent
    end
    ids
  end

  def ancestor_of?(tome)
    tome.ancestor_ids.include?(id)
  end
end
