module JilDrafts
  # A drafted change in the thread: what it does in a sentence or two, the
  # columns that change, the code as a diff, and Approve / Reject. Once it's
  # decided it folds down to its header and says how it went, with Undo on an
  # applied one.
  #
  # Like a production script's card, the message only holds which draft it is,
  # and what it shows is read from the draft each time it's painted.
  #
  # The session's questions and failures are notes beside it. A reply to the
  # card or to a note goes back to the session (ByteMessageIntake).
  module Card
    module_function

    KIND = "jil_draft".freeze
    NOTE = "jil_draft_note".freeze
    COLUMNS = {
      "name"        => "Name",
      "description" => "Description",
      "listener"    => "Listener",
      "cron"        => "Cron",
      "enabled"     => "Enabled",
    }.freeze
    VERBS = { "create" => "New task", "update" => "Change to", "delete" => "Archive" }.freeze

    def post!(draft)
      conversation = conversation_for(draft)
      return nil if conversation.nil?

      ::Buddy::CompanionDelivery.deliver_plain(
        user:         draft.user,
        conversation: conversation,
        text:         body(draft),
        metadata:     { "kind" => KIND, "jil_draft_id" => draft.id },
        push_title:   "#{heading(draft)}: approve?",
      )
    end

    def note!(draft, text, failed: false)
      conversation = conversation_for(draft)
      return nil if conversation.nil?

      ::Buddy::CompanionDelivery.deliver_plain(
        user:         draft.user,
        conversation: conversation,
        text:         text.to_s,
        metadata:     { "kind" => NOTE, "jil_draft_id" => draft.id, "failed" => (true if failed) }.compact,
        push_title:   "Drafting #{draft.title}",
      )
    end

    def conversation_for(draft)
      target = draft.byte_conversation
      target = ByteConversation.for_self_initiated(draft.user) if target.nil? || target.archived?
      target
    end

    def heading(draft)
      "#{VERBS.fetch(draft.action.to_s, "Change to")} #{draft.title}"
    end

    # What the message says without the card: the push, a copy, Buddy's history.
    def body(draft)
      ["**#{heading(draft)}**", draft.summary].compact.join("\n")
    end

    def messages(draft)
      ByteMessage.where(user_id: draft.user_id).where(
        "byte_messages.metadata->>'kind' = ? AND byte_messages.metadata->>'jil_draft_id' = ?",
        KIND,
        draft.id.to_s,
      )
    end

    def draft_for(message)
      return nil if message.nil? || message.metadata.to_h["kind"] != KIND

      JilDraft.find_by(id: message.metadata.to_h["jil_draft_id"], user_id: message.user_id)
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
        id:      :byte,
        channel: :byte,
        data:    { kind: :message, message: message.as_wire, update: true },
      })
    end

    # What the client draws the card from.
    def wire(message)
      draft = draft_for(message)
      return nil if draft.nil?

      {
        id:         draft.id,
        heading:    heading(draft),
        summary:    draft.summary,
        status:     draft.status,
        superseded: message.metadata.to_h["superseded"] == true,
        decidable:  draft.status_proposed?,
        undoable:   draft.status_applied? && draft.activity_id.present?,
        url:        task_url(draft),
        columns:    columns(draft),
        diff_html:  diff_html(draft),
      }
    end

    def task_url(draft)
      return nil if draft.task_id.nil?

      Rails.application.routes.url_helpers.jil_task_url(draft.task_id)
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
    # rest folded away. A new task's code is all added; an archived one shows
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
        return "<div class=\"jd-line jd-gap\">⋯ #{text} unchanged #{"line".pluralize(text)}</div>"
      end

      mark = { added: "+", removed: "-", same: " " }.fetch(kind)
      code = text.to_s.empty? ? " " : highlighted(text)
      "<div class=\"jd-line jd-#{kind}\"><span class=\"jd-mark\">#{mark}</span>#{code}</div>"
    end

    def highlighted(text)
      JilHighlight.html(text)
    rescue StandardError
      ERB::Util.html_escape(text)
    end
  end
end
