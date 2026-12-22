# == Schema Information
#
# Table name: conversation_actions
#
#  id              :bigint           not null, primary key
#  buttons         :jsonb            not null
#  decided_at      :datetime
#  decision        :jsonb            not null
#  expires_at      :datetime
#  kind            :integer          default("permission"), not null
#  multi_select    :boolean          default(FALSE), not null
#  state           :integer          default("pending"), not null
#  talent_input    :jsonb            not null
#  talent_name     :string
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  message_id      :bigint
#  request_id      :string           not null
#  user_id         :bigint           not null
#
class ConversationAction < ApplicationRecord
  belongs_to :user
  belongs_to :conversation
  belongs_to :message, optional: true

  enum :kind,  { permission: 0, plan: 1, question: 2, speak: 3, custom: 4 }
  enum :state, { pending: 0, decided: 1, expired: 2, aborted: 3 }

  scope :active, -> { where(state: :pending).where("expires_at IS NULL OR expires_at > ?", Time.current) }

  # A form that stops waiting, however it stops, takes its tick with it.
  after_update_commit -> { Familiar::FormAction.stop_tick!(id) }, if: -> {
    talent_name == Familiar::FormAction::TALENT_NAME && saved_change_to_state? && !pending?
  }
  after_destroy_commit -> { Familiar::FormAction.stop_tick!(id) }, if: -> { talent_name == Familiar::FormAction::TALENT_NAME }

  # Overall default expiry for a pending action. Long enough for a user
  # to walk back to their phone from another room; short enough that a
  # forgotten action doesn't wedge a Claude turn forever.
  DEFAULT_TTL = 10.minutes

  # Opt out of the default entirely, for actions where nothing is waiting on a
  # decision and the question stays open until it's answered.
  #
  # A flag rather than passing `expires_at: nil`, because the default is applied
  # with `||=` — a caller-supplied nil is indistinguishable from not having said
  # anything, which is exactly how a relayed question ended up on a ten-minute
  # fuse (prod action 505).
  attr_accessor :never_expires

  before_validation on: :create do
    self.request_id ||= SecureRandom.uuid
    self.expires_at ||= DEFAULT_TTL.from_now unless never_expires
  end

  # Payload consumed by the PWA to render an action-request message.
  # Compact + self-describing so the client doesn't need to know the
  # request kind to render it correctly.
  def as_wire
    {
      request_id:   request_id,
      kind:         kind,
      state:        state,
      talent_name:  talent_name,
      talent_input: talent_input,
      buttons:      buttons,
      multi_select: multi_select,
      decision:     decision,
      expires_at:   expires_at&.iso8601(3),
      decided_at:   decided_at&.iso8601(3),
    }
  end

  # Convenience constructor for callers that want the full "message +
  # action + broadcast" bundle in one call. Used by Incantation / other
  # in-process senders that don't go through the Mac webhook path.
  #
  # Returns the created ConversationAction. The associated message is available
  # via `.message`.
  def self.create_request!(user:, conversation:, kind:, buttons:, title: nil, subtitle: nil, body: nil, talent_name: nil, talent_input: {}, multi_select: false, timeout_seconds: DEFAULT_TTL)
    action = new(
      user:         user,
      conversation: conversation,
      kind:         kind,
      talent_name:  talent_name,
      talent_input: talent_input,
      buttons:      buttons,
      multi_select: multi_select,
      expires_at:   timeout_seconds.from_now,
    )
    action.save!

    message = conversation.messages.create!(
      user:         user,
      direction:    :inbound,
      state:        :delivered,
      body:         body.to_s,
      metadata:     {
        kind:              :"action-request",
        action_request_id: action.request_id,
        action_kind:       kind.to_s,
        action_state:      :pending,
        talent_name:       talent_name,
        talent_input:      talent_input,
        buttons:           buttons,
        multi_select:      multi_select,
        title:             title,
        subtitle:          subtitle,
        expires_at:        action.expires_at.iso8601(3),
      },
      delivered_at: Time.current,
    )
    action.update!(message_id: message.id)

    MonitorChannel.broadcast_to(user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :message, message: message.as_wire },
    })

    action
  end

  # Kinds a hook on the Mac sits waiting on. They carry their own Deny, and a
  # card put away without one would leave that hook blocked until it times out.
  UNDISMISSABLE_KINDS = %w[permission plan].freeze

  # Cards whose row of buttons gives way to a line saying what became of it.
  BUTTON_CARDS = [
    Familiar::MessageButtons::TALENT_NAME,
    Familiar::FeatureRequests::TALENT_NAME,
    Familiar::CallAsk::TALENT_NAME,
    FeatureBuilder::QuestionCard::TALENT_NAME,
  ].freeze

  def dismissable?
    pending? && UNDISMISSABLE_KINDS.exclude?(kind)
  end

  # The × on a card: put away without an answer. Nothing runs, and the card
  # settles into the thread like an answered one instead of holding the bottom
  # until it expires. A repeat tap, or one after it was answered, does nothing.
  def dismiss!
    return false unless dismissable?

    update!(
      state:      :aborted,
      decided_at: Time.current,
      decision:   { value: nil, source: "dismissed" },
      buttons:    self.class.cancel_waiting(buttons),
    )
    message&.tap do |msg|
      merged = (msg.metadata || {}).merge(
        "action_state"      => "dismissed",
        "action_decided_at" => decided_at.iso8601(3),
        **dismissed_card(msg.metadata.to_h),
      )
      msg.update!(metadata: merged)
    end
    true
  end

  # A checklist's rows each carry a status, and the ones nobody ticked are now
  # never going to run. A row that already ran keeps its tick.
  def self.cancel_waiting(rows)
    Array(rows).map { |row| row["status"].to_s == "pending" ? row.merge("status" => "cancelled") : row }
  end

  # What each kind of card reads to know it's settled, besides `action_state`.
  def dismissed_card(meta)
    card = {}
    card["buttons"] = self.class.cancel_waiting(meta["buttons"]) if meta["buttons"].present?
    if meta["form"].present?
      card["form"] = meta["form"].merge("status" => "submitted", "receipt" => "Skipped ✓", "decided" => "dismissed")
    end
    card["buttons_outcome"] = "Skipped" if BUTTON_CARDS.include?(talent_name)
    card
  end

  # Record the user's decision. Idempotent — a repeat tap or a race with
  # the timeout marker won't re-write a decided state.
  def apply_decision!(value:, source: :user)
    return false unless pending?

    self.state       = :decided
    self.decided_at  = Time.current
    self.decision    = { value: value, source: source.to_s }
    save!
    message&.tap do |msg|
      merged = (msg.metadata || {}).merge(
        "action_state"      => "decided",
        "action_decision"   => decision,
        "action_decided_at" => decided_at.iso8601(3),
      )
      msg.update!(metadata: merged, state: :delivered)
    end
    true
  end
end
