module Buddy
  # Executes checkbox proposals on a ByteAction. There are two shapes:
  #
  #   Incremental (Buddy checklists, the live path): `execute_ids` names the
  #   specific rows the user just checked. Each is run; every OTHER row is
  #   left pending and still tappable. The action only flips to :decided once
  #   nothing is left pending. This is what lets a checkbox trigger the moment
  #   it's tapped without cancelling the rows the user hasn't gotten to yet.
  #
  #   One-shot (legacy / non-Buddy multi-selects): `execute_ids` is nil, so
  #   the checked set is read from the recorded decision and every UNchecked
  #   row is a decline -> cancelled. The whole action decides in one pass.
  #
  # Rows already resolved (executed/partial/failed) are never re-run, so
  # repeated taps and overlapping jobs are idempotent. The read-execute-write
  # runs under `with_lock` so concurrent taps can't clobber the buttons JSON.
  module ProposalExecutor
    module_function

    def perform(byte_action_id, execute_ids=nil)
      action = ByteAction.find(byte_action_id)
      user = action.user
      incremental = !execute_ids.nil?

      buttons = nil
      deferred = []

      action.with_lock do
        # Re-read inside the lock so an earlier overlapping tap's writes are
        # visible — that's what makes "skip already-resolved" actually skip.
        buttons = (action.buttons || []).map(&:deep_dup)

        requested = if incremental
          Array(execute_ids).to_set(&:to_i)
        else
          Array(action.decision.is_a?(Hash) ? action.decision["value"] : action.decision).to_set(&:to_i)
        end

        execution_order(buttons).each do |btn|
          id = btn["id"].to_i
          # Already acted on — never re-run (idempotent across repeat taps).
          next if RESOLVED.include?(btn["status"].to_s)

          unless requested.include?(id)
            # Incremental leaves untouched rows pending (still tappable); the
            # one-shot path treats an unchecked row as a decline.
            btn["status"] = "cancelled" unless incremental
            next
          end

          tool = Buddy::Tools[btn["tool_name"].to_sym]
          if tool.nil?
            btn["status"] = "failed"
            btn["error_message"] = "unknown tool #{btn["tool_name"]}"
            next
          end

          # Rehydrate a proposal-shaped hash so tool receipt/label procs can
          # read from ctx.proposal["payload"] uniformly.
          proposal_shape = { "id" => id, "payload" => btn["payload"], "tool_name" => btn["tool_name"] }
          ctx = Buddy::ToolContext.new(user, proposal: proposal_shape, conversation: action.byte_conversation)

          count = (btn["count"] || 1).to_i
          outcomes = []
          count.times {
            outcomes << Buddy::Tools.dispatch(tool, symbolize_payload(btn["payload"]), ctx)
          }

          # Each run is its own row on the activity page; the button names them
          # so undoing from either place settles both.
          btn["activity_ids"] = outcomes.filter_map { |o| o[:activity_id] }
          if outcomes.all? { |o| o[:ok] }
            btn["status"] = "executed"
            btn["result"] = outcomes.first[:data]
            btn["receipt"] = safe_receipt(tool, outcomes.first[:data], ctx)
            # A tapped row that changed something undo can put back can be
            # unchecked, same as a pre-checked Level-2 one. Level 2 set this and
            # Level 3 never did, which is how `undo` became a one-way door: it
            # removed a chore completion and there was no way back to it.
            btn["undoable"] = outcomes.any? { |o| o[:undoable] }
          elsif outcomes.any? { |o| o[:ok] }
            btn["status"] = "partial"
            btn["result"] = outcomes.map { |o| o[:data] }
            btn["error_message"] = outcomes.reject { |o| o[:ok] }.map { |o| o[:error] }.first
          else
            btn["status"] = "failed"
            btn["error_message"] = outcomes.first[:error]
          end
        end

        # The action is done only when no row is still awaiting a tap.
        all_resolved = buttons.none? { |b| b["status"].to_s == "pending" }
        executed_ids = buttons.select { |b| RESOLVED.include?(b["status"].to_s) }.map { |b| b["id"] }

        action.buttons  = buttons
        action.decision = { "value" => executed_ids, "source" => "user" }
        if all_resolved && action.pending?
          action.state      = :decided
          action.decided_at = Time.current
          # Anything the model queued BEHIND this checklist has been waiting for
          # exactly this moment. Claimed under the lock so two taps racing can't
          # both send it; run below, outside the lock, since these post messages
          # and broadcast.
          deferred = Buddy::ProposalBuilder.claim_deferred(action)
        end
        action.save!
      end

      # Broadcast the re-rendered checklist. Incremental stays "pending" while
      # rows remain so the client keeps the untouched checkboxes live.
      msg = action.byte_message
      if msg
        new_meta = (msg.metadata || {}).merge(
          "action_state" => action.decided? ? "decided" : "pending",
          "buttons"      => buttons,
        )
        msg.update!(metadata: new_meta)
        broadcast(user, msg)
      end

      # No receipt bubble. THE ROW IS THE RECEIPT — it ticks, it locks, it wears
      # a ✓, and it carries the tool's own words underneath (see `rowNote` in
      # multi_select.js). A message repeating that is a second broadcast about
      # something the person is already looking at, and on a checklist worked
      # through one box at a time it is one per box - each bubble saying what the
      # ticked row directly above it already said.
      #
      # A FAILURE needs no bubble either - a failed row is red with the error
      # inline on it, which is more than the summary line ever carried.

      # Last, so it reads in the order it happened: the checklist result, then
      # whatever was waiting on it. Only runs if something actually executed — a
      # follow-up announcing a move the person cancelled is the same lie in
      # slower motion.
      if deferred.any?
        ran = buttons.any? { |b| b["status"].to_s == "executed" }
        Buddy::ProposalBuilder.advance_queue!(action, deferred, executed: ran)
      end

      # NOTE: tapping a checkbox no longer moves the pet's face. The mood is a
      # persistent expression Buddy sets deliberately via [[mood:]]; a mechanical
      # confirm/undo shouldn't yank it to happy-then-neutral (that flash-then-
      # revert was the exact bug we're fixing). The face stays as Buddy left it.

      action
    end

    RESOLVED = %w[executed partial failed].freeze

    # Tools that TAKE A RECORD AWAY. Within one checklist these settle before
    # anything that adds, whatever order the model listed them in.
    #
    # "Undo that Puppy Down, it was Chelsea" proposed the re-credit above the
    # undo and both were ticked together, so `complete_chore` ran while the row
    # it replaced was still there: the cooldown anchored on the completion that
    # was about to be deleted and the new one paid nothing. The undo itself was
    # fine - it resolved its completion id when the card was BUILT, so it still
    # removed the right row afterwards. Only the order costs anything, and it
    # costs it silently.
    #
    # One direction, always. A removal running first can't spoil a creation -
    # the creation is the state they asked to end up in - while a creation
    # running first collides with whatever the removal was about to free.
    UNDOING_TOOLS = %w[
      undo
      undo_chore_completion
      cancel_reminder
      cancel_timer
      delete_event
      drop_idea
      forget_routine
      forget_term
      remove_inventory_item
      remove_list_item
      unlink_records
    ].to_set.freeze

    # The rows in the order they should RUN, which is not the order they are
    # drawn in. `each_with_index` carries the model's own order in as the
    # tiebreak because `sort_by` is not stable, and shuffling the rows that
    # tie would be a second ordering bug wearing the fix for the first.
    def execution_order(buttons)
      buttons.each_with_index.sort_by { |btn, i|
        [UNDOING_TOOLS.include?(btn["tool_name"].to_s) ? 0 : 1, i]
      }.map(&:first)
    end

    # Uncheck-to-undo for a Level-2 row. Reverses every stashed revert
    # descriptor on the button (a counted row carries several), flips it to
    # `undone`, and broadcasts the re-rendered checklist + a short receipt. A
    # revert that's already gone (e.g. the completion was deleted elsewhere) is
    # treated as success — the end state is the same.
    #
    # A row whose tool calls ran inside interactions is undone THROUGH them, so
    # whatever the call set off (a chore its log completed, a list item it
    # ticked) goes back too, and "undo" and the checkbox can never disagree.
    # Rows from before interactions existed keep their descriptors.
    def undo!(byte_action_id, button_id)
      action = ByteAction.find(byte_action_id)
      user = action.user
      live = Array(action.buttons).find { |b| b["id"].to_i == button_id.to_i }
      interactions = (undoable_interactions(live) if live && live["status"].to_s == "executed")
      if interactions.present?
        begin
          interactions.each { |interaction| Undo.check!(interaction) }
        rescue Undo::Blocked => e
          # Still done: the row stays ticked and says what is in the way.
          update_row!(action.id, button_id) { |btn| btn["error_message"] = e.message }
          raise
        end
        interactions.each { |interaction| Undo.revert!(interaction) }
        return action.reload
      end

      Interaction.start(user, source: :undo, label: "undo #{live&.dig("title")}") {
        revert_row!(action, button_id)
      }

      msg = action.byte_message
      if msg
        msg.update!(metadata: (msg.metadata || {}).merge("buttons" => action.buttons))
        broadcast(user, msg)
      end

      action
    end

    # The interactions this row's calls ran in that recorded something and
    # haven't been undone another way.
    def undoable_interactions(button)
      ids = BuddyActivity.where(id: Array(button["activity_ids"])).where.not(interaction_id: nil)
      Interaction.not_undone.where(id: ids.select(:interaction_id)).where(
        id: InteractionEffect.select(:interaction_id),
      ).to_a
    end

    # Flips a row to undone, or back to done after a redo, without touching
    # what it did: the interaction's own walk already put that back.
    def mark_row!(byte_action_id, button_id, undone:, note: nil)
      update_row!(byte_action_id, button_id) { |btn, action|
        if Buddy::ListChecklist.card?(action)
          # A list card's row mirrors its item: back on the list is a fresh
          # row to tick again, not a finished one.
          undone ? Buddy::ListChecklist.reset(btn) : Buddy::ListChecklist.mark_ticked(btn)
        else
          mark_finished_row(btn, undone: undone, note: note)
        end
      }
    end

    # Changes one row in place and redraws the checklist for every open chat.
    def update_row!(byte_action_id, button_id)
      action = ByteAction.find(byte_action_id)
      action.with_lock do
        buttons = (action.buttons || []).map(&:deep_dup)
        btn = buttons.find { |b| b["id"].to_i == button_id.to_i }
        return action if btn.nil?

        yield(btn, action)
        action.buttons = buttons
        action.save!
      end

      msg = action.byte_message
      if msg
        msg.update!(metadata: (msg.metadata || {}).merge("buttons" => action.buttons))
        broadcast(action.user, msg)
      end
      action
    end

    def mark_finished_row(btn, undone:, note:)
      result = btn["result"] || {}
      if undone
        btn["status"] = "undone"
        btn["undoable"] = false
        result["undone"] = true
        btn["undo_note"] = note if note.present?
      else
        btn["status"] = "executed"
        btn["undoable"] = true
        result.delete("undone")
        btn.delete("undo_note")
      end
      btn.delete("error_message")
      btn["result"] = result
    end

    def revert_row!(action, button_id)
      summary = nil
      action.with_lock do
        buttons = (action.buttons || []).map(&:deep_dup)
        btn = buttons.find { |b| b["id"].to_i == button_id.to_i }
        return if btn.nil?
        return unless btn["undoable"] && btn["status"].to_s == "executed"

        result  = btn["result"] || {}
        reverts = result["reverts"].presence || [result["revert"]].compact
        summaries = reverts.filter_map { |rv| revert_one(rv) }

        btn["status"]    = "undone"
        btn["undoable"]  = false
        result["undone"] = true
        btn["result"]    = result
        summary = summaries.first
        # Onto the ROW, for the same reason the tool receipt goes there: the
        # words are worth keeping ("unmarked Dishes" says which of three), and
        # the row is where the person just tapped.
        btn["undo_note"] = "Undone - #{summary}" if summary.present?
        BuddyActivity.mark_undone!(btn["activity_ids"], note: summary)

        action.buttons = buttons
        action.save!
      end
      summary
    end

    class << self
      private

      def symbolize_payload(hash)
        (hash || {}).transform_keys(&:to_sym)
      end

      # Reverse one descriptor; a row that's "already gone" counts as undone.
      def revert_one(descriptor)
        Buddy::Reverter.call(descriptor)
      rescue StandardError => e
        Rails.logger.warn("[Buddy::ProposalExecutor] undo revert failed: #{e.class}: #{e.message}")
        nil
      end

      def safe_receipt(tool, data, ctx)
        tool[:receipt].call(data, ctx).to_s
      rescue StandardError => e
        Rails.logger.warn("[Buddy::ProposalExecutor] receipt raised: #{e.class}: #{e.message}")
        nil
      end

      # Receipt is built from the rows that transitioned THIS pass (plus, for
      # the one-shot path, the rows it just cancelled) — never the whole
      # checklist, so an incremental tap only ever reports its own row.
      def broadcast(user, message)
        MonitorChannel.broadcast_to(user, {
          id:      :byte,
          channel: :byte,
          data:    { kind: :message, message: message.as_wire },
        })
      end
    end
  end
end
