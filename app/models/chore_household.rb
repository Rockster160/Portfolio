# == Schema Information
#
# Table name: chore_households
#
#  id            :bigint           not null, primary key
#  name          :text             default(""), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  agenda_id     :bigint
#  owner_user_id :bigint           not null
#
class ChoreHousehold < ApplicationRecord
  include Dispellable

  # Only the Household calendar, the one setting a familiar changes here.
  dispellable label: ->(_household) { "Household calendar" }, only: [:agenda_id]

  belongs_to :owner_user, class_name: "User"
  # The calendar its household chores show on, picked on that calendar's
  # settings. None picked keeps them off every calendar.
  belongs_to :agenda, optional: true

  has_many :memberships,
    class_name: "ChoreHouseholdMembership",
    dependent:  :destroy
  has_many :members, through: :memberships, source: :user
  has_many :chores, dependent: :destroy
  has_many :box_shares, dependent: :destroy
  has_many :icons, class_name: "HouseholdIcon", dependent: :destroy
  # Rails' default inflector mangles "bonuses" → "bonuse"; pin the class.
  has_many :chore_streak_bonuses, class_name: "ChoreStreakBonus", dependent: :destroy

  validates :name, presence: true

  after_create :ensure_owner_membership
  after_update_commit :sync_agenda, if: :saved_change_to_agenda_id?

  def member_user_ids
    memberships.pluck(:user_id)
  end

  # The member somebody meant by a bare name. First name exactly, then a
  # username it is contained in - the same two passes in the same order that
  # Familiar::TalentContext#resolve_household_user has always used, moved here so
  # there is one answer to "who is <name>" rather than one per caller. Nil when
  # nobody goes by it, which the caller has to handle: reaching the wrong person
  # is worse than reaching nobody.
  def member_named(name)
    wanted = name.to_s.downcase.strip
    return nil if wanted.empty?

    people = members.to_a
    people.find { |user| user.first_name.to_s.downcase == wanted } ||
      people.find { |user| user.username.to_s.downcase.include?(wanted) }
  end

  def manager?(user)
    return false if user.nil?
    return true if user.id == owner_user_id

    memberships.where(user_id: user.id, role: :manager).exists?
  end

  def member?(user)
    return false if user.nil?

    memberships.where(user_id: user.id).exists?
  end

  def owner?(user)
    user.present? && user.id == owner_user_id
  end

  private

  def sync_agenda
    ChoreAgenda.enqueue(id)
  end

  def ensure_owner_membership
    return if memberships.where(user_id: owner_user_id).exists?

    memberships.create!(user_id: owner_user_id, role: :manager)
  end
end
