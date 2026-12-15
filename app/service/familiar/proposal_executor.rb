module Familiar
  # Executes checkbox proposals on a ConversationAction. There are two shapes:
  #
  #   Incremental (Familiar checklists, the live path): `execute_ids` names the
  #   specific rows the user just checked. Each is run; every OTHER row is
  #   left pending and still tappable. The action only flips to :decided once
  #   nothing is left pending. This is what lets a checkbox trigger the moment
  #   it's tapped without cancelling the rows the user hasn't gotten to yet.
  #
  #   One-shot (legacy / non-Familiar multi-selects): `execute_ids` is nil, so
  #   the checked set is read from the recorded decision and every UNchecked
  #   row is a decline -> cancelled. The whole action decides in one pass.
  #
  # Rows already resolved (executed/partial/failed) are never re-run, so
  # repeated taps and overlapping jobs are idempotent. The read-execute-write
  # runs under `with_lock` so concurrent taps can't clobber the buttons JSON.
  module ProposalExecutor
    module_function

    def perform(conversation_action_id, execute_ids=nil)
      action = ConversationAction.find(conversation_action_id)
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

          talent = Familiar::Talents[btn["talent_name"].to_sym]
          if talent.nil?
            btn["status"] = "failed"
            btn["error_message"] = "unknown talent #{btn["talent_name"]}"
            next
          end

          # Rehydrate a proposal-shaped hash so talent receipt/label procs can
          # read from ctx.proposal["payload"] uniformly.
          proposal_shape = { "id" => id, "payload" => btn["payload"], "talent_name" => btn["talent_name"] }
          ctx = Familiar::TalentContext.new(user, proposal: proposal_shape, conversation: action.conversation)

          count = (btn["count"] || 1).to_i
          outcomes = []
          count.times {
            outcomes << Familiar::Talents.dispatch(talent, symbolize_payload(btn["payload"]), ctx)
          }

          # Each run is its own row on the activity page; the button names them
          # so dispelling from either place settles both.
          btn["activity_ids"] = outcomes.filter_map { |o| o[:activity_id] }
          if outcomes.all? { |o| o[:ok] }
            btn["status"] = "executed"
            btn["result"] = outcomes.first[:data]
            btn["receipt"] = safe_receipt(talent, outcomes.first[:data], ctx)
            # A tapped row that changed something a dispel can put back can be
            # unchecked, same as a pre-checked Level-2 one. Without it a removal
            # tapped on a Level-3 row would be a one-way door.
            btn["dispellable"] = outcomes.any? { |o| o[:dispellable] }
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
          deferred = Familiar::ProposalBuilder.claim_deferred(action)
        end
        action.save!
      end

      # Broadcast the re-rendered checklist. Incremental stays "pending" while
      # rows remain so the client keeps the untouched checkboxes live.
      msg = action.message
      if msg
        new_meta = (msg.metadata || {}).merge(
          "action_state" => action.decided? ? "decided" : "pending",
          "buttons"      => buttons,
        )
        msg.update!(metadata: new_meta)
        broadcast(user, msg)
      end

      # No receipt bubble. THE ROW IS THE RECEIPT — it ticks, it locks, it wears
      # a ✓, and it carries the talent's own words underneath (see `rowNote` in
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
        Familiar::ProposalBuilder.advance_queue!(action, deferred, executed: ran)
      end

      # NOTE: tapping a checkbox no longer moves the pet's face. The mood is a
      # persistent expression the familiar sets deliberately via [[mood:]]; a mechanical
      # confirm/dispel shouldn't yank it to happy-then-neutral (that flash-then-
      # revert was the exact bug we're fixing). The face stays as the familiar left it.

      action
    end

    RESOLVED = %w[executed partial failed].freeze

    # Talents that TAKE A RECORD AWAY. Within one checklist these settle before
    # anything that adds, whatever order the model listed them in.
    #
    # A removal and a re-credit ticked together would otherwise let
    # `complete_chore` run while the row it replaces is still there: the
    # cooldown anchors on the completion about to be deleted and the new one
    # pays nothing. The removal resolves its completion id when the card is
    # BUILT, so it still removes the right row afterwards. Only the order costs
    # anything, and it costs it silently.
    #
    # One direction, always. A removal running first can't spoil a creation -
    # the creation is the state they asked to end up in - while a creation
    # running first collides with whatever the removal was about to free.
    REMOVING_TALENTS = %w[
      dispel
      remove_chore_completion
      cancel_reminder
      cancel_timer
      delete_event
      drop_idea
      forget_ritual
      forget_term
      remove_inventory_item
      remove_list_item
      remove_builder_item
      unlink_records
    ].to_set.freeze

    # The rows in the order they should RUN, which is not the order they are
    # drawn in. `each_with_index` carries the model's own order in as the
    # tiebreak because `sort_by` is not stable, and shuffling the rows that
    # tie would be a second ordering bug wearing the fix for the first.
    def execution_order(buttons)
      buttons.each_with_index.sort_by { |btn, i|
        [REMOVING_TALENTS.include?(btn["talent_name"].to_s) ? 0 : 1, i]
      }.map(&:first)
    end

    # Uncheck-to-dispel for a Level-2 row. Reverses every stashed revert
    # descriptor on the button (a counted row carries several), flips it to
    # `dispelled`, and broadcasts the re-rendered checklist + a short receipt. A
    # revert that's already gone (e.g. the completion was deleted elsewhere) is
    # treated as success — the end state is the same.
    #
    # A row whose talent calls ran inside interactions is dispelled THROUGH
    # them, so whatever the call set off (a chore its log completed, a list item
    # it ticked) goes back too, and `dispel` and the checkbox can never
    # disagree. Rows from before interactions existed keep their descriptors.
    def dispel!(conversation_action_id, button_id)
      action = ConversationAction.find(conversation_action_id)
      user = action.user
      live = Array(action.buttons).find { |b| b["id"].to_i == button_id.to_i }
      interactions = (dispellable_interactions(live) if live && live["status"].to_s == "executed")
      if interactions.present?
        begin
          interactions.each { |interaction| Dispel.check!(interaction) }
        rescue Dispel::Blocked => e
          # Still done: the row stays ticked and says what is in the way.
          update_row!(action.id, button_id) { |btn| btn["error_message"] = e.message }
          raise
        end
        interactions.each { |interaction| Dispel.revert!(interaction) }
        return action.reload
      end

      Interaction.start(user, source: :dispel, label: "dispel #{live&.dig("title")}") {
        revert_row!(action, button_id)
      }

      msg = action.message
      if msg
        msg.update!(metadata: (msg.metadata || {}).merge("buttons" => action.buttons))
        broadcast(user, msg)
      end

      action
    end

    # Ticking a dispelled row back on recasts it: each dispel that walked the
    # row's calls back is itself walked back, and FamiliarSync re-ticks the row.
    def recast!(conversation_action_id, button_id)
      action = ConversationAction.find(conversation_action_id)
      live = Array(action.buttons).find { |b| b["id"].to_i == button_id.to_i }
      dispels = (recastable_dispels(live) if live && live["status"].to_s == "dispelled")
      return action if dispels.blank?

      begin
        dispels.each { |dispel|
          Dispel.check!(dispel, title: dispel.reverts.title, recasting: true)
        }
      rescue Dispel::Blocked => e
        update_row!(action.id, button_id) { |btn| btn["error_message"] = e.message }
        raise
      end
      dispels.each { |dispel| Dispel.recast!(dispel) }
      action.reload
    end

    # The dispels still standing over this row's calls.
    def recastable_dispels(button)
      ids = FamiliarActivity.where(id: Array(button["activity_ids"])).where.not(interaction_id: nil)
      dispelled = Interaction.where(id: ids.select(:interaction_id)).where.not(dispel_id: nil)
      dispels = Interaction.not_dispelled.where(id: dispelled.select(:dispel_id))
      dispels.where.not(reverts_id: nil).to_a
    end

    # The interactions this row's calls ran in that recorded something and
    # haven't been dispelled another way.
    def dispellable_interactions(button)
      ids = FamiliarActivity.where(id: Array(button["activity_ids"])).where.not(interaction_id: nil)
      Interaction.not_dispelled.where(id: ids.select(:interaction_id)).where(
        id: InteractionEffect.select(:interaction_id),
      ).to_a
    end

    # Flips a row to dispelled, or back to done after a recast, without
    # touching what it did: the interaction's own walk already put that back.
    def mark_row!(conversation_action_id, button_id, dispelled:, note: nil)
      update_row!(conversation_action_id, button_id) { |btn, action|
        if Familiar::ListChecklist.card?(action)
          # A list card's row mirrors its item: back on the list is a fresh
          # row to tick again, not a finished one.
          dispelled ? Familiar::ListChecklist.reset(btn) : Familiar::ListChecklist.mark_ticked(btn)
        else
          mark_finished_row(btn, dispelled: dispelled, note: note)
        end
      }
    end

    # Changes one row in place and redraws the checklist for every open chat.
    def update_row!(conversation_action_id, button_id)
      action = ConversationAction.find(conversation_action_id)
      action.with_lock do
        buttons = (action.buttons || []).map(&:deep_dup)
        btn = buttons.find { |b| b["id"].to_i == button_id.to_i }
        return action if btn.nil?

        yield(btn, action)
        action.buttons = buttons
        action.save!
      end

      msg = action.message
      if msg
        msg.update!(metadata: (msg.metadata || {}).merge("buttons" => action.buttons))
        broadcast(action.user, msg)
      end
      action
    end

    def mark_finished_row(btn, dispelled:, note:)
      result = btn["result"] || {}
      if dispelled
        btn["status"] = "dispelled"
        btn["dispellable"] = false
        # Only a row a dispel interaction walked back has one to recast.
        btn["recastable"] = true
        result["dispelled"] = true
        btn["dispel_note"] = note if note.present?
      else
        btn["status"] = "executed"
        btn["dispellable"] = true
        btn.delete("recastable")
        result.delete("dispelled")
        btn.delete("dispel_note")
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
        return unless btn["dispellable"] && btn["status"].to_s == "executed"

        result  = btn["result"] || {}
        reverts = result["reverts"].presence || [result["revert"]].compact
        summaries = reverts.filter_map { |rv| revert_one(rv) }

        btn["status"]       = "dispelled"
        btn["dispellable"]  = false
        result["dispelled"] = true
        btn["result"]       = result
        summary = summaries.first
        # Onto the ROW, for the same reason the talent receipt goes there: the
        # words are worth keeping ("unmarked Dishes" says which of three), and
        # the row is where the person just tapped.
        btn["dispel_note"] = "Dispelled - #{summary}" if summary.present?
        FamiliarActivity.mark_dispelled!(btn["activity_ids"], note: summary)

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

      # Reverse one descriptor; a row that's "already gone" counts as dispelled.
      def revert_one(descriptor)
        Familiar::Reverter.call(descriptor)
      rescue StandardError => e
        Rails.logger.warn(
          "[Familiar::ProposalExecutor] dispel revert failed: #{e.class}: #{e.message}",
        )
        nil
      end

      def safe_receipt(talent, data, ctx)
        talent[:receipt].call(data, ctx).to_s
      rescue StandardError => e
        Rails.logger.warn("[Familiar::ProposalExecutor] receipt raised: #{e.class}: #{e.message}")
        nil
      end

      # Receipt is built from the rows that transitioned THIS pass (plus, for
      # the one-shot path, the rows it just cancelled) — never the whole
      # checklist, so an incremental tap only ever reports its own row.
      def broadcast(user, message)
        MonitorChannel.broadcast_to(user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: message.as_wire },
        })
      end
    end
  end
end
