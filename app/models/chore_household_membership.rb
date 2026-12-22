# == Schema Information
#
# Table name: chore_household_memberships
#
#  id                 :bigint           not null, primary key
#  role               :integer          default("member"), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  chore_household_id :bigint           not null
#  user_id            :bigint           not null
#
class ChoreHouseholdMembership < ApplicationRecord
  ROLES = { member: 0, manager: 1 }.freeze

  enum :role, ROLES, default: :member

  belongs_to :chore_household
  belongs_to :user

  validates :user_id, uniqueness: true

  # `users.chore_household_id` is a denormalized cache of this row so
  # chore endpoints can read the household without a join; the
  # membership row is the source of truth.
  after_commit :sync_crystal,  on: [:create, :update]
  after_commit :clear_crystal, on: :destroy

  # Boxes open to the household open and close along with who is in it.
  after_save :refresh_box_access, if: -> { saved_change_to_chore_household_id? || saved_change_to_user_id? }
  after_destroy :refresh_box_access
  # A personal chore nobody is assigned goes on every member's calendar.
  after_commit :sync_agenda, on: [:create, :destroy]

  private

  def refresh_box_access
    BoxAccess.refresh_household!([chore_household_id, chore_household_id_before_last_save].compact.uniq, [user_id])
  end

  def sync_agenda
    ChoreAgenda.enqueue_if_shown(chore_household_id)
  end

  def sync_crystal
    return if user.chore_household_id == chore_household_id

    user.update_column(:chore_household_id, chore_household_id)
  end

  def clear_crystal
    return if user.nil?
    return if user.chore_household_id != chore_household_id

    user.update_column(:chore_household_id, nil)
  end
end
