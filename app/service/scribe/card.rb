module Scribe
  # A drafted change in the thread: what it does in a sentence or two, the
  # columns that change, the code as a diff, and Approve / Reject. Once it's
  # decided it folds down to its header and says how it went, with Dispel on an
  # applied one.
  #
  # Like a production script's card, the message only holds which draft it is,
  # and what it shows is read from the draft each time it's painted.
  #
  # The session's questions and failures are notes beside it. A reply to the
  # card or to a note goes back to the session (MessageIntake).
  module Card
    module_function

    KIND = "spell_draft".freeze
    NOTE = "spell_draft_note".freeze
    COLUMNS = {
      "name"             => "Name",
      "description"      => "Description",
      "attunement"       => "Attunement",
      "prophecy"         => "Prophecy",
      "enabled"          => "Enabled",
      "familiar_enabled" => "Familiar can run it",
    }.freeze
    VERBS = { "create" => "New spell", "update" => "Change to", "delete" => "Archive" }.freeze

    def post!(draft)
      conversation = conversation_for(draft)
      return nil if conversation.nil?

      ::Familiar::CompanionDelivery.deliver_plain(
        user:         draft.user,
        conversation: conversation,
        text:         body(draft),
        metadata:     { "kind" => KIND, "spell_draft_id" => draft.id },
        push_title:   "#{heading(draft)}: approve?",
      )
    end

    def note!(draft, text, failed: false)
      conversation = conversation_for(draft)
      return nil if conversation.nil?

      ::Familiar::CompanionDelivery.deliver_plain(
        user:         draft.user,
        conversation: conversation,
        text:         text.to_s,
        metadata:     {
          "kind"           => NOTE,
          "spell_draft_id" => draft.id,
          "failed"         => (true if failed),
        }.compact,
        push_title:   "Drafting #{draft.title}",
      )
    end

    def conversation_for(draft)
      target = draft.conversation
      target = Conversation.for_self_initiated(draft.user) if target.nil? || target.archived?
      target
    end

    def heading(draft)
      "#{VERBS.fetch(draft.action.to_s, "Change to")} #{draft.title}"
    end

    # What the message says without the card: the push, a copy, the familiar's history.
    def body(draft)
      ["**#{heading(draft)}**", draft.summary].compact.join("\n")
    end

    def messages(draft)
      Message.where(user_id: draft.user_id).where(
        "messages.metadata->>'kind' = ? AND messages.metadata->>'spell_draft_id' = ?",
        KIND,
        draft.id.to_s,
      )
    end

    def draft_for(message)
      return nil if message.nil? || message.metadata.to_h["kind"] != KIND

      SpellDraft.find_by(id: message.metadata.to_h["spell_draft_id"], user_id: message.user_id)
    end

    # The cards for an earlier proposal, once a revised one is posted below.
    def supersede!(draft)
      messages(draft).includes(:user).find_each { |message|
        next if message.metadata.to_h["superseded"]

        message.update!(metadata: message.metadata.to_h.merge("superseded" => true))
        broadcast!(message)
      }
    end

    def repaint!(draft)
      messages(draft).includes(:user).find_each { |message| broadcast!(message) }
    end

    def broadcast!(message)
      MonitorChannel.broadcast_to(message.user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :message, message: message.as_wire, update: true },
      })
    end

    # What the client draws the card from.
    def wire(message)
      draft = draft_for(message)
      return nil if draft.nil?

      {
        id:          draft.id,
        heading:     heading(draft),
        summary:     draft.summary,
        status:      draft.status,
        superseded:  message.metadata.to_h["superseded"] == true,
        decidable:   draft.status_proposed?,
        dispellable: draft.status_applied? && draft.activity_id.present?,
        url:         spell_url(draft),
        columns:     columns(draft),
        diff_html:   diff_html(draft),
      }
    end

    def spell_url(draft)
      return nil if draft.spell_id.nil?

      Rails.application.routes.url_helpers.arcana_spell_url(draft.spell_id)
    end

    # Each column the change touches, before and after, as text.
    def columns(draft)
      return [] if draft.action_delete?

      before = draft.before.to_h
      after  = draft.after
      COLUMNS.filter_map { |key, label|
        was = before[key]
        now = after[key]
        next if was == now
        next if draft.action_create? && now.blank?

        { key: key, label: label, before: shown(was), after: shown(now) }
      }
    end

    def shown(value)
      return "" if value.nil?
      return value ? "Yes" : "No" if [true, false].include?(value)

      value.to_s
    end

    # The code as a diff, a few unchanged lines around each change and the
    # rest folded away. A new spell's code is all added; an archived one shows
    # nothing, since none of it changes.
    def diff_html(draft)
      return "" if draft.action_delete?

      before = draft.before.to_h["code"].to_s
      after  = draft.after["code"].to_s
      return "" if before == after

      rows = Diff.lines(before, after)
      rows = Diff.hunks(rows) unless draft.action_create?
      rows.map { |kind, text| row_html(kind, text) }.join
    end

    def row_html(kind, text)
      if kind == :gap
        unchanged = "⋯ #{text} unchanged #{"line".pluralize(text)}"
        return "<div class=\"spell-draft-line spell-draft-gap\">#{unchanged}</div>"
      end

      mark = { added: "+", removed: "-", same: " " }.fetch(kind)
      code = text.to_s.empty? ? " " : highlighted(text)
      marked = "<span class=\"spell-draft-mark\">#{mark}</span>#{code}"
      "<div class=\"spell-draft-line spell-draft-#{kind}\">#{marked}</div>"
    end

    def highlighted(text)
      ArcanaHighlight.html(text)
    rescue StandardError
      ERB::Util.html_escape(text)
    end
  end
end
