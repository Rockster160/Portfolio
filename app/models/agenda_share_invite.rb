# == Schema Information
#
# Table name: agenda_share_invites
#
#  id            :bigint           not null, primary key
#  permission    :integer          default("editor"), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  agenda_id     :bigint           not null
#  invited_by_id :bigint
#  user_id       :bigint           not null
#

# Someone who already has an account, asked onto a shared calendar. Nothing of
# the calendar shows for them until they accept, which makes the AgendaShare;
# ignoring it deletes the invite and leaves nothing behind. Someone new, added
# by an email nobody has signed up with, skips this: their invite email's link
# is their answer (AgendaMembers).
class AgendaShareInvite < ApplicationRecord
  belongs_to :agenda
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  enum :permission, AgendaShare.permissions, default: :editor

  validates :user_id, uniqueness: { scope: :agenda_id }

  after_create_commit :announce
  after_commit :update_badge, on: [:create, :destroy]

  def accept!
    share = nil
    transaction do
      share = agenda.agenda_shares.find_or_create_by!(user: user) { |made|
        made.permission = permission
      }
      destroy!
    end
    agenda.broadcast!
    share
  end

  def ignore!
    destroy!
  end

  private

  def announce
    AgendaShareInviteNotifyWorker.perform_async(id)
  end

  # The settings button's badge counts these, so every open page of theirs
  # hears when one comes or goes.
  def update_badge
    AgendaPreference.for(user).broadcast!
  end
end
