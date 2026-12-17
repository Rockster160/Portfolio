# == Schema Information
#
# Table name: feature_roles
#
#  id         :bigint           not null, primary key
#  flags      :jsonb            not null
#  given_to   :integer          default("hand_picked"), not null
#  name       :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#

# A named set of feature flags, held by any number of people. Only the site
# admin edits these.
#
# `given_to` decides who holds it without being added by hand: `guests` is held
# by every guest account for as long as it stays a guest, and `sign_ups` is
# added to each person as their registration completes, after which it is an
# ordinary assignment that can be taken away.
class FeatureRole < ApplicationRecord
  has_many :user_feature_roles, dependent: :delete_all
  has_many :users, through: :user_feature_roles

  enum :given_to, { hand_picked: 0, guests: 1, sign_ups: 2 }, prefix: :given_to

  validates :name, presence: true
  validate :flags_known

  before_validation { self.flags = Array(flags).map(&:to_s).uniq.sort }
  # Prepended so it reads the holders before `dependent: :delete_all` removes them.
  before_destroy(prepend: true) { @holder_ids = user_feature_roles.pluck(:user_id) }
  after_commit :refresh_holders

  def flag?(flag) = flags.include?(flag.to_s)

  def set_flag(flag, held)
    self.flags = held ? flags | [flag.to_s] : flags - [flag.to_s]
  end

  private

  def flags_known
    unknown = flags.reject { |flag| ::FeatureFlag.valid?(flag) }
    errors.add(:flags, "include unknown #{unknown.join(", ")}") if unknown.any?
  end

  # Whoever holds it now, plus every guest when it is or was given to guests.
  def refresh_holders
    return unless destroyed? || saved_change_to_flags? || saved_change_to_given_to?

    was_given_to = saved_change_to_given_to? ? given_to_before_last_save : given_to
    ::FeatureFlag.refresh!(
      user_ids: @holder_ids || user_feature_roles.pluck(:user_id),
      guests:   [given_to, was_given_to].include?("guests"),
    )
  end
end
