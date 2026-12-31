module Familiar
  # Reverses a single change the familiar made, from a `revert` descriptor the talent
  # stashed on its execute result (which the executor persists onto the
  # proposal button). Dispel itself walks interactions now (see Dispel); this puts
  # back the rows of models that aren't Dispellable yet, through
  # Dispel::Descriptors, and the checklist rows from before interactions.
  #
  # Descriptor shape (all string/symbol-indifferent):
  #   { op: "created", model: "ActionEvent", id: 42, summary: "..." }
  #   { op: "updated", model: "AgendaItem",  id: 7,  before: {...}, summary }
  #   { op: "recreated", model: "ActionEvent", attrs: {...}, summary }
  #
  # Deliberately narrow: only models whose reversal is clean. These are the
  # models Level-2 (execute-then-dispel) talents create/remove — logging an event,
  # adding an agenda item, completing a chore, adding/removing a list item —
  # so unchecking a pre-checked row can cleanly walk it back.
  module Reverter
    module_function

    MODELS = {
      "ActionEvent"           => "ActionEvent",
      "AgendaItem"            => "AgendaItem",
      # A recurring add creates the SCHEDULE, not the rows - its occurrences are
      # `dependent: :destroy`, so removing it takes the whole series with it and
      # the dispel is as clean as it is for a single item.
      "AgendaSchedule"        => "AgendaSchedule",
      "Lore"                  => "Lore",
      # One addition to a thread. Notes are append-only by design, so dispelling
      # one really does delete it — there's no earlier version to fall back to,
      # and leaving a mis-heard note in a thread poisons every later read of it.
      "LoreNote"              => "LoreNote",
      # `cancel_reminder` deletes rather than switching off (the panel's toggle
      # is a separate thing), so a dispel has to be able to put the whole row back.
      "FamiliarReminder"      => "FamiliarReminder",
      "Lookout"               => "Lookout",
      # A hearth's settings (pins, groups) live in its thread's metadata. Only
      # ever `updated`, and only the keys the change touched are put back, so an
      # a dispel never rewinds anything else the thread holds.
      "Conversation"          => "Conversation",
      "Chore"                 => "Chore",
      "ChoreCompletion"       => "ChoreCompletion",
      # A hearth's credit button. Nothing hangs off one, so dispelling it is a
      # plain destroy.
      "ChoreCreditButton"     => "ChoreCreditButton",
      "ChoreWithdrawal"       => "ChoreWithdrawal",
      "ListItem"              => "ListItem",
      # One beat on a job application. Notes are append-only the same way idea
      # notes are, so dispelling one really does delete it - and a note logged off
      # a misread email is exactly the sort of thing that gets unchecked a
      # second later.
      "JobNote"               => "JobNote",
      # Never created by a talent, only UPDATED: an `offer`/`rejected`/`withdrew`
      # note settles the whole application, and JobNote#settle_application bails
      # on destroy, so dispelling the note alone would take the row away and leave
      # the job marked rejected. add_job_note stashes a second descriptor
      # putting the status back.
      "JobApplication"        => "JobApplication",
      # A box or an item in the physical inventory — the same row either way.
      # Removing one takes everything inside it, so `remove_inventory_item`
      # stashes a `reverts:` LIST covering the whole subtree, parents first.
      "Box"                   => "Box",
      # A photo of what's in a box. Recreating one needs its blob to still be
      # around; see `recreate`.
      "BoxImage"              => "BoxImage",
      # Who a removed box was shared with, put back along with it.
      "BoxShare"              => "BoxShare",
      # All of one box's sharing, and a person's default for their boxes. Only
      # ever `updated`.
      "BoxSharing"            => "Box",
      "HouseholdBoxAccess"    => "User",
      # Vocabulary. Nothing hangs off a glossary entry, so a plain destroy is
      # the whole dispel — and a mis-taught word is exactly the sort of thing
      # somebody unchecks a second after saying it.
      "HouseholdGlossaryTerm" => "HouseholdGlossaryTerm",
      # A pairing between two records. Dispelling one stops future propagation; it
      # deliberately does NOT unwind whatever the link already did, because that
      # already happened and has its own dispel row.
      "RecordLink"            => "RecordLink",
      # Only ever `updated`, and only ever read_at/archived_at: confirming a
      # job-mail card files the beat AND clears the mail, so unticking has to
      # put the mail back in the inbox alongside taking the note off the board.
      # Nothing here creates or destroys an Email - one is a copy of a message
      # that lives on a mail server, and deleting the copy would not be a dispel
      # of anything.
      "Email"                 => "Email",
      # A Spell the familiar made, changed or archived once it was approved
      # (apply_spell_draft). Changes put the old columns back; a spell it made is
      # archived, the same as deleting one in the editor.
      "Spell"                 => "Spell",
      # A person's hot links and the places showing them, both columns on the
      # person. Only ever `updated`, and only those two columns are put back.
      "HotLinks"              => "User",
      # An Arcana instance a talent sent a shift to or moved a timer on. Only
      # ever `updated`, with the whole `data` column: forms, signs and timers
      # are worked out together, so putting one back alone would leave the
      # rest describing a form it isn't in. The wake-up the engine moved is a
      # Vow, which the same walk puts back itself.
      "Instance"              => "Instance",
      # A List Builder or Meal Builder, where each item is one entry in its `items` column. Only
      # ever `updated`, and only the one item the change touched is put back, so stock tapped on
      # the page since is kept.
      "ListBuilder"           => "ListBuilder",
      "MealBuilder"           => "MealBuilder",
      # A trainer board, where a plan's ticks live in its `data` column. Only the one day is
      # unticked, so what was tapped on the board since is kept.
      "QuestBoard"            => "QuestBoard",
    }.freeze

    # Models where dispelling a create HIDES the row instead of deleting it, and
    # the columns that hiding moved. Putting one back is a flip of those
    # columns, so `inverse` hands out an `updated` descriptor rather than a
    # `recreated` one - re-creating would leave the hidden original sitting
    # next to a fresh duplicate.
    SOFT_CREATE_DISPEL = {
      "Lore"       => %w[status],
      "Chore"      => %w[archived_at],
      # `remove` cancels an agenda item rather than destroying it, so putting
      # one back has always been a flip of these two - it just wasn't listed,
      # and the `recreated` branch it fell to would have left the cancelled
      # original sitting beside a fresh duplicate. Item 1009 was dispelled by a
      # mistap and the answer to "I tapped it by mistake!" was "Easy sorted",
      # with nothing put back and nothing that could have.
      "AgendaItem" => %w[status cancelled_at],
      "Spell"      => %w[archived_at],
    }.freeze

    def reversible?(revert)
      r = normalize(revert)
      return false if r[:op].blank?

      r[:op].to_s == "recreated" ? MODELS.key?(r[:model].to_s) : (r[:id].present? && MODELS.key?(r[:model].to_s))
    end

    # Reverses the descriptor. Returns a short human summary; raises on failure.
    def call(revert)
      r = normalize(revert)
      case r[:op].to_s
      when "created"   then remove(r)
      when "updated"   then revert_update(r)
      when "recreated" then recreate(r)
      when "reattached" then reattach(r)
      when "stock" then restock(r)
      when "plan_day" then unmark_plan_day(r)
      else raise "nothing here to dispel"
      end
      r[:summary].to_s.presence || "Dispelled."
    end

    # The descriptor that would put back whatever `call(revert)` is ABOUT to
    # take away. Must be built BEFORE reversing, because for a create the whole
    # point is to read the row while it still exists.
    #
    # Prod: a dispel removed a chore completion carrying the note "built rocking
    # chair", and there was no way back - `remove` destroyed the row and kept
    # nothing, so re-marking the chore produced a bare completion with the note
    # gone. A dispel has to be dispellable, or it's a delete with a friendly name.
    #
    # Only creates need this. An `updated` descriptor already carries `before`,
    # and a `recreated` one is itself the inverse of a delete.
    def inverse(revert)
      r = normalize(revert)
      return nil unless r[:op].to_s == "created"
      return nil unless MODELS.key?(r[:model].to_s)

      rec = find_record(r)
      return nil if rec.nil?

      summary = "put #{r[:summary].to_s.sub(/\Aunmarked\s+/i, "").presence || "it"} back"
      soft    = SOFT_CREATE_DISPEL[r[:model].to_s]
      if soft
        return {
          "op"      => "updated",
          "model"   => r[:model].to_s,
          "id"      => rec.id,
          "before"  => rec.attributes.slice(*soft),
          "summary" => summary,
        }
      end

      {
        "op"      => "recreated",
        "model"   => r[:model].to_s,
        "attrs"   => restorable_attrs(rec),
        "summary" => summary,
      }
    end

    # Everything except the identity and the bookkeeping Rails owns. `id` is
    # deliberately dropped: the row is coming back as a new record, and holding
    # the old primary key would collide with anything created since.
    SKIP_ATTRS = %w[id created_at updated_at].freeze

    def restorable_attrs(rec)
      rec.attributes.except(*SKIP_ATTRS)
    end

    def normalize(revert)
      revert.respond_to?(:with_indifferent_access) ? revert.with_indifferent_access : {}
    end

    def klass(name)
      raise "can't dispel #{name}" unless MODELS.key?(name.to_s)

      MODELS[name.to_s].constantize
    end

    def find!(r)
      rec = find_record(r)
      raise "it's already gone" if rec.nil?

      rec
    end

    # By the model's PRIMARY KEY, which is not always the `id` column. Box
    # declares `param_key` - the handle off the QR label - and also HAS an
    # ordinary `id` column, so `find_by(id: "F4KJ")` doesn't raise, it compares
    # a text handle against a bigint and quietly finds nothing. Every dispel of a
    # box came back "it's already gone" while the box sat there.
    def find_record(r)
      model = klass(r[:model])
      model.find_by(model.primary_key => r[:id])
    end

    # A move of one item's stock on a builder, put back by moving it the other
    # way, so anything that changed the stock since is kept.
    def unmark_plan_day(r)
      board = find!(r)
      TrainerPlan.new(board).unmark!(r[:day])
      board.broadcast_saved
    end

    def restock(r)
      moved = find!(r).adjust_stock!(r[:name], -r[:by].to_i)
      raise "#{r[:name]} isn't on that list anymore" if moved.nil?
    end

    # Dispel a create → remove what was just added (soft where the model allows).
    # Event mutations invoke the :event scope + broadcast (ActionEvent has no
    # model callback for it), the SAME as an in-app change.
    # Dispel an edit to a date of a repeat that had no row of its own until the
    # edit made one. Reverting the FIELDS would leave a detached row holding the
    # rule's own values beside an excluded date — invisible, and skipped by the
    # next change to the series. Putting it back in the cycle is what actually
    # returns the calendar to how it looked.
    def reattach(r)
      rec = find!(r)
      raise "that one is back on its normal schedule already" unless AgendaOccurrence.reattach!(rec)
    end

    def remove(r)
      rec = find!(r)
      case r[:model].to_s
      when "ActionEvent"
        rec.destroy!
        ActionEventNotifier.notify(rec.user, rec, :removed, auth: :familiar, auth_id: rec.user_id)
      when "AgendaItem"      then rec.update!(status: :cancelled, cancelled_at: Time.current)
      # Destroyed rather than cancelled, unlike a single item. A series dispelled
      # seconds after it was made has no history worth keeping, and a cancelled
      # schedule would go on materializing occurrences nobody asked for. Its
      # items are `dependent: :destroy`, so they go with it.
      when "AgendaSchedule"  then rec.destroy!
      # Dropped, not destroyed. "I didn't mean that" is the same gesture as
      # telling the familiar to forget one, and it lands the same way - out of the
      # pool, off the prompt, still there if the dispel gets dispelled.
      when "Lore"            then rec.update!(status: :dropped)
      when "LoreNote"        then rec.destroy!
      when "JobNote"         then rec.destroy!
      # Its notes are `dependent: :destroy`. Dispelling "you just started tracking
      # this" is a gesture about the row, and the only thing on it is the first
      # beat that arrived with it — so taking both leaves nothing half-made.
      # A row that has been added to since is a different matter, and refusing
      # loudly beats quietly eating a timeline.
      when "JobApplication"
        raise "#{rec.company} has a timeline now - remove the notes first" if rec.notes.count > 1

        rec.destroy!
      # Archived, not destroyed. A chore owns its completions and its streak
      # history, and dispelling "you just made this" must not take a month of
      # someone's record with it. Archiving is also what the Chores app itself
      # does for "delete", so this lands the same way removing it by hand would
      # — including the cascade to sub-chores and the :archived Arcana invocation.
      when "Chore"           then rec.update!(archived_at: Time.current)
      # Go through ChoreCompletionUndoer so the streak rebuilds AND the Chores app
      # gets the broadcast — not just a silent destroy.
      when "ChoreCompletion" then ChoreCompletionUndoer.call(rec.user, rec)
      # `soft_destroy` on its own is a bare `update(deleted_at:)` and fires
      # nothing. Everything downstream of a list — the Before Bed HASS flag most
      # of all — hangs off the `:removed` Arcana invocation, so a dispel that skips it
      # empties the list and leaves the house believing it is still full. Same
      # shape as `ListItem.remove`, which is the door every other caller uses.
      when "ListItem"        then rec.notify_arcana(:removed) if rec.soft_destroy
      # Contents are `dependent: :destroy`, so this would take them with it.
      # Dispelling "you just added the camping tote" is a gesture about the tote;
      # if things have been put in it since, somebody meant to put them there
      # and refusing loudly is the only answer that doesn't quietly eat them.
      when "Box"
        raise "there are things in #{rec.name} now - empty it first" if rec.boxes.any?

        rec.destroy!
      when "BoxImage" then rec.destroy!
      when "Spell" then rec.archive!
      when "HouseholdGlossaryTerm" then rec.destroy!
      when "RecordLink"            then rec.destroy!
      when "ChoreWithdrawal"
        rec.destroy!
        refresh_balance(rec.user)
      # The chores rail is what makes every hearth in the house fetch again.
      when "ChoreCreditButton"
        rec.destroy!
        ChoreBroadcaster.broadcast_changes!(rec.created_by_user)
      end
    end

    # A balance change is invisible until the goal cards are recomputed and the
    # Chores app is told, so both halves of a withdrawal dispel have to do what
    # ChoreWithdrawalsController does.
    def refresh_balance(user)
      ChoreGoal.refresh_all_for(user)
      ChoreBroadcaster.broadcast_changes!(user)
    end

    # Dispel an edit → put the previous values back.
    def revert_update(r)
      before = (r[:before] || {}).to_h
      raise "no prior values recorded" if before.empty?

      rec = find!(r)
      return revert_metadata(rec, before) if r[:model].to_s == "Conversation"
      return revert_hot_links(rec, before) if r[:model].to_s == "HotLinks"
      return BoxSharing.new(rec).put_back!(before) if r[:model].to_s == "BoxSharing"
      return rec.update!(before.with_indifferent_access.slice(:household_box_access)) if r[:model].to_s == "HouseholdBoxAccess"
      return Familiar::Builders.put_back!(rec, before) if Familiar::Builders::MODELS.key?(r[:model].to_s)

      rec.update!(before)
      # AgendaItem and Chore re-broadcast via their own model callbacks; the
      # other two need to be told, or the Chores/Events app keeps showing the
      # edited values.
      case r[:model].to_s
      when "ActionEvent"
        ActionEventNotifier.notify(rec.user, rec, :changed, auth: :familiar, auth_id: rec.user_id)
      when "ChoreCompletion"
        ChoreStreak.rebuild_for!(rec.user, rec.chore) if before.key?("day_key") || before.key?(:day_key)
        ChoreBroadcaster.broadcast_changes!(rec.user, rec.chore)
      end
    end

    # Puts back only the metadata keys the change touched - nil meaning the key
    # wasn't there - and tells the hearth's open screens.
    def revert_metadata(convo, before)
      restore = before.to_h.with_indifferent_access.fetch(:metadata, {}).to_h
      meta = convo.metadata.to_h
      restore.each { |key, value| value.nil? ? meta.delete(key.to_s) : meta[key.to_s] = value }
      convo.update!(metadata: meta)
      convo.broadcast_changed!
    end

    # Puts back the hot links and their places as they were, and tells every
    # phone, the way saving them from the Hot links page does.
    def revert_hot_links(user, before)
      user.update!(before.to_h.with_indifferent_access.slice(:hot_links, :hot_link_places))
      AppDevices::HotLinks.nudge(user)
    end

    # Dispel a hard delete → recreate from the stored attributes. A removed list
    # item goes back through the list's own add path (soft-undelete + resort)
    # rather than a bare create!, so it lands like the app re-added it.
    def recreate(r)
      attrs = (r[:attrs] || {}).to_h
      raise "nothing to recreate" if attrs.empty?

      if r[:model].to_s == "ListItem"
        list = List.find(attrs["list_id"] || attrs[:list_id])
        return list.list_items.add(attrs["name"] || attrs[:name])
      end

      rec = klass(r[:model]).create!(attrs)
      case r[:model].to_s
      # The row comes back either way; the picture only if its blob outlived
      # the delete. ActiveStorage purges in a background job, so within the
      # dispel window it usually has — and when it hasn't, a box with no photo
      # beats refusing to put the box back at all.
      when "BoxImage"
        blob = ::ActiveStorage::Blob.find_by(id: r[:blob_id])
        rec.file.attach(blob) if blob
      # Re-adding a deleted event invokes the :event scope + broadcast, same as
      # a fresh log.
      when "ActionEvent"
        ActionEventNotifier.notify(rec.user, rec, :added, auth: :familiar, auth_id: rec.user_id)
      # A completion coming back has to rebuild the streak and tell the Chores
      # app, exactly as removing it did — otherwise the row is in the database
      # but the app still shows the day as missed.
      when "ChoreCompletion"
        ChoreStreak.rebuild_for!(rec.user, rec.chore)
        ChoreBroadcaster.broadcast_changes!(rec.user, rec.chore, related: (rec.chore.parent_chore if rec.chore.sub_chore?))
      when "ChoreWithdrawal"
        refresh_balance(rec.user)
      end
      rec
    end

    # A talent that touched several rows in one go (editing both of today's water
    # completions) stashes `reverts:`; everything else stashes a single
    # `revert:`. Both shapes read out as a list so callers walk one path.
    def descriptors(result)
      raw = result["reverts"].presence || result[:reverts].presence
      raw ||= [result["revert"] || result[:revert]]
      Array(raw).compact
    end
  end
end
