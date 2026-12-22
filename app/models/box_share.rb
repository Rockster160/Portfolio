# == Schema Information
#
# Table name: box_shares
#
#  id                 :bigint           not null, primary key
#  box_key            :text             not null
#  permission         :integer          default("viewer"), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  chore_household_id :bigint
#  user_id            :bigint
#

# One line of a box's own sharing: what the owner's household, or one person,
# may do with it. A person's line beats their household's in both directions,
# which is what `hidden` is for: everyone at home but them.
#
# These are what was asked for, not what anyone gets. BoxAccess caps them by
# the box it is in and writes the answer onto the boxes.
class BoxShare < ApplicationRecord
  belongs_to :box, class_name: "Box", primary_key: :param_key, foreign_key: :box_key, inverse_of: :shares
  belongs_to :user, optional: true
  belongs_to :chore_household, optional: true

  enum :permission, { hidden: 0, viewer: 1, editor: 2 }, default: :viewer

  validate :one_target
  validates :permission, exclusion: { in: %w[hidden], message: "is for one person" }, if: :chore_household_id?

  after_destroy :refresh_access, unless: -> { destroyed_by_association&.active_record == Box }
  after_save :refresh_access

  private

  def one_target
    errors.add(:base, "must be for a household or a person") unless [user_id, chore_household_id].one?(&:present?)
  end

  def refresh_access
    BoxAccess.refresh!(box.user_id, box_key)
  end
end
