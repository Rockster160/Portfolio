# == Schema Information
#
# Table name: chore_credit_buttons
#
#  id                 :bigint           not null, primary key
#  color              :text
#  label              :text             not null
#  sort_order         :integer
#  tags               :text             default([]), not null, is an Array
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  chore_household_id :bigint           not null
#  chore_id           :bigint           not null
#  created_by_user_id :bigint           not null
#  credit_user_id     :bigint
#

# A custom hearth button that, on a press, marks one chore done and credits a
# chosen household member for it — the "Dishes, by Chelsea" button beside the
# "Dishes, by me" one. The chore system already lands pebbles, streak and that
# person's automations on whoever is credited (ChoreCompleter's `user:`), so
# this only has to say WHICH chore and WHO: the press records a completion for
# `credit_user`, recorded_by whoever tapped.
#
# A button with no `credit_user` is for whoever did it: on a hearth that asks
# who did each chore it's marked done by nobody and the hearth's owner is asked
# (ChoreWhoDidIt), anywhere else it credits whoever pressed it.
#
# Household-scoped and grouped by `tag`, exactly like the chores it completes, so
# a shared hearth shows the same buttons to everyone in the house. It touches
# nothing about the thread it is pressed on — not the pet, not the pinned/primary
# conversation — so a hearth is only ever a hearth, whichever familiar is wearing it.
class ChoreCreditButton < ApplicationRecord
  include Dispellable

  # Its place on the hearth moves when the buttons around it are reordered.
  dispellable label: ->(button) { "#{button.label} button" }, ignore: [:sort_order]

  belongs_to :chore_household
  belongs_to :created_by_user, class_name: "User"
  belongs_to :chore
  belongs_to :credit_user, class_name: "User", optional: true

  validates :label, presence: true
  validate  :chore_in_household
  validate  :credit_user_in_household

  # A button sits on a hearth when it shares a group with it — `tagged`,
  # `tag_names` and write-time normalization of the `tags` array come from the
  # concern.
  include GroupTaggable

  # A hearth's buttons: those in ANY of its groups, in the order they were added.
  scope :for_hearth, ->(tags) { tagged(tags).order(Arel.sql("sort_order ASC NULLS LAST, id ASC")) }

  # How the hearth draws it: a stateless "tap to credit" circle wearing its
  # chore's icon. Carries its own colour and the ids a press needs; `short_name`
  # mirrors the field a chore cell reads for its title and first-letter
  # fallback, so the client paints it the same way without a special case.
  def hearth_item
    {
      kind:           :credit,
      id:             id,
      name:           label,
      short_name:     label,
      color:          color.presence,
      chore_id:       chore_id,
      credit_user_id: credit_user_id,
    }.merge(ChoreSerializer.new(chore, viewer: nil).icon_fields)
  end

  private

  def chore_in_household
    return if chore.nil? || chore.chore_household_id == chore_household_id

    errors.add(:chore, "must be in the same household")
  end

  def credit_user_in_household
    return if credit_user.nil? || credit_user.chore_household_id == chore_household_id

    errors.add(:credit_user, "must be in the same household")
  end
end
