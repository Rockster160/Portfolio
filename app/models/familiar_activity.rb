# == Schema Information
#
# Table name: familiar_activities
#
#  id              :bigint           not null, primary key
#  dispel_note     :text
#  dispelled_at    :datetime
#  error_message   :text
#  ok              :boolean          default(TRUE), not null
#  payload         :jsonb            not null
#  receipt         :text
#  reverts         :jsonb            not null
#  talent_name     :text             not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint
#  interaction_id  :bigint
#  user_id         :bigint           not null
#
class FamiliarActivity < ApplicationRecord
  belongs_to :user
  belongs_to :conversation, optional: true
  # The interaction the call ran in; dispelling it walks back everything the call
  # set off, not just the row the talent made.
  belongs_to :interaction, optional: true

  # Kept long enough to answer "what did Familiar do last week".
  RETAIN_FOR = 90.days
  PAYLOAD_LIMIT = 4_000

  scope :recent, -> { order(created_at: :desc, id: :desc) }
  scope :expired, -> { where(created_at: ...RETAIN_FOR.ago) }

  # A talent that only looks something up changed nothing, so there's nothing
  # to list or dispel. An answering talent that `acts` did change something.
  def self.recorded?(talent)
    !talent[:answers] || talent[:acts]
  end

  # Called from Familiar::Talents.dispatch for every call it runs. Recording must
  # never be the reason a talent fails, so this returns nil rather than raising.
  def self.record!(talent, payload, ctx, outcome)
    return unless recorded?(talent)
    return if ctx&.user.nil?

    data = outcome[:data].is_a?(Hash) ? outcome[:data] : {}
    create!(
      user:           ctx.user,
      conversation:   ctx.conversation,
      interaction_id: ::Interaction.current_id,
      talent_name:    talent[:name],
      payload:        compact_payload(payload),
      ok:             outcome[:ok],
      error_message:  outcome[:error].to_s.truncate(1_000).presence,
      receipt:        (receipt_for(talent, outcome[:data], ctx) if outcome[:ok]),
      reverts:        outcome[:ok] ? Familiar::Reverter.descriptors(data).as_json : [],
    )
  rescue StandardError => e
    Rails.logger.warn("[FamiliarActivity] couldn't record #{talent[:name]}: #{e.class}: #{e.message}")
    nil
  end

  def self.receipt_for(talent, data, ctx)
    return if talent[:receipt].nil?

    talent[:receipt].call(data, ctx).to_s.truncate(500).presence
  rescue StandardError
    nil
  end

  def self.compact_payload(payload)
    json = payload.to_h.as_json
    json.to_json.length > PAYLOAD_LIMIT ? { truncated: true } : json
  end

  def self.mark_dispelled!(ids, note: nil)
    ids = Array(ids).compact
    return if ids.empty?

    where(id: ids, dispelled_at: nil).update_all(
      dispelled_at: Time.current,
      dispel_note:  note,
      updated_at:   Time.current,
    )
  end

  def dispellable?
    return false unless ok? && dispelled_at.nil?
    return true if walkable?

    Familiar::Reverter.descriptors("reverts" => reverts).any? { |rv| Familiar::Reverter.reversible?(rv) }
  end

  def walkable?
    interaction.present? && !interaction.dispelled? && interaction.effects.exists?
  end

  # The checklist row this call was made from, when it came from one. Dispelling
  # through the row keeps the chat's checkbox in step with this page.
  def checklist_row
    actions = ConversationAction.where(user_id: user_id)
    actions = actions.where("buttons @> ?", [{ activity_ids: [id] }].to_json)
    action = actions.order(id: :desc).first
    button = action && Array(action.buttons).find { |btn| Array(btn["activity_ids"]).include?(id) }
    [action, button] if button
  end

  # Returns the summary of what was put back; raises when nothing can be.
  def dispel!
    raise "that's already been dispelled" if dispelled_at.present?
    raise "nothing here to dispel" unless dispellable?

    action, button = checklist_row
    if button
      # Unticked in the chat, or dispelled by asking, before this page caught up.
      live = button["status"].to_s == "executed" && button["dispellable"] &&
        !button.dig("result", "dispelled")
      unless live
        self.class.mark_dispelled!(id)
        raise "that's already been dispelled"
      end

      Familiar::ProposalExecutor.dispel!(action.id, button["id"])
      reload.dispel_note.presence || "Dispelled."
    elsif walkable?
      Dispel.revert!(interaction).reply
    else
      label = "dispel #{talent_name.tr("_", " ")}"
      summary = ::Interaction.start(user, source: :dispel, label: label) {
        reverts.map { |rv| Familiar::Reverter.call(rv) }.first
      }
      self.class.mark_dispelled!(id, note: summary)
      summary
    end
  end
end
