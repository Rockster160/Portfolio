# == Schema Information
#
# Table name: message_shares
#
#  id              :bigint           not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  message_id      :bigint           not null
#  user_id         :bigint           not null
#
class MessageShare < ApplicationRecord
  # One message, shown in a second person's thread, WITHOUT a second copy of it.
  #
  # The doorbell frame is one event. It was previously delivered by writing the
  # row twice — once per thread — and then keeping the pair in step by hand:
  # CompanionRelay#bridge! set `metadata["relay_twin"]` on both, and
  # Familiar::Reactions wrote every tapback to both rows so one person's 👍 would
  # show up for the other. Two rows that must never disagree is a maintenance
  # tax paid forever, and everything added later (edits, attachments, action
  # state) has to remember to pay it.
  #
  # So the message keeps ONE home — the conversation that produced it, which is
  # also who authored it and where its attachments hang — and a share points a
  # second conversation at it. Reactions, files and metadata are then shared by
  # construction rather than by mirroring: there is only one row to react to.
  belongs_to :message
  belongs_to :conversation
  # The recipient. Derivable from the conversation, but denormalized because
  # unread counting and "what's shared with me" both scope by person, and both
  # would otherwise join through conversations on every read.
  belongs_to :user

  validates :message_id, uniqueness: { scope: :conversation_id }

  validate :not_its_own_home

  scope :for_conversation, ->(conversation) { where(conversation: conversation) }

  # Share a message into a conversation. Idempotent: re-delivering the same
  # frame is a no-op rather than a duplicate row or a raise, because the callers
  # are notification paths that can legitimately fire twice.
  def self.share!(message, conversation)
    return nil if message.conversation_id == conversation.id

    share = find_or_create_by!(message: message, conversation: conversation) { |s|
      s.user = conversation.user
    }
    share.broadcast!
    share
  end

  # Show a message to one other person, in their own Familiar thread.
  #
  # ONE person rather than the household: a doorbell frame is for whoever
  # actually wants the front door, and fanning it at everyone under the roof
  # turns a useful ping into one people learn to swipe away.
  #
  # Pushed as well as broadcast: the broadcast reaches a screen that's already
  # open, the push reaches a pocket, and a doorbell is mostly the second case.
  # Returns nil when there's nowhere to put it, so callers can stay quiet
  # rather than claim a delivery.
  def self.share_with!(message, to:)
    return nil if to.nil?

    conversation = Conversation.for_self_initiated(to) || Conversation.default_for(to)
    return nil if conversation.nil? || !conversation.familiar?

    share = share!(message, conversation)
    MessageNotifier.notify(to, message) if share
    share
  end

  # Put it on the recipient's screen. Addressed to THEIR conversation, because
  # the client routes by the thread a frame names and the row's own id names a
  # thread they can't see.
  def broadcast!
    MonitorChannel.broadcast_to(user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :message, message: message.as_wire(conversation_id: conversation_id) },
    })
  rescue StandardError => e
    Rails.logger.warn("[MessageShare] broadcast failed for #{id}: #{e.class}: #{e.message}")
  end

  private

  # A message is already in its home conversation; a share saying so would make
  # it appear twice in the one thread that definitely has it.
  def not_its_own_home
    return if message.nil? || conversation_id.nil?
    return unless message.conversation_id == conversation_id

    errors.add(:conversation, "already owns this message")
  end
end
