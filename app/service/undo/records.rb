module Undo
  # Puts back one row on an Undoable model.
  #
  # A create is taken away, an update gets its old columns, a destroy comes back
  # with its original id. Each is checked first against what the interaction
  # left: a row edited since is kept, because overwriting someone's later
  # change is worse than leaving the earlier one.
  #
  # Saves skip validation. These are values the row already held, and a rule
  # that has changed since (a uniqueness check another row now trips) must not
  # stop it going back. Callbacks still run, so views hear about it; the Jil
  # bus is quiet for the whole walk (Undo::VIEW_TRIGGERS).
  module Records
    module_function

    # What a view needs telling after a row is put back, for the models whose
    # own callbacks don't already do it.
    REFRESH = {
      "ActionEvent"       => ->(event, op) {
        ::ActionEventNotifier.notify(event.user, event, NOTIFY_ACTION.fetch(op))
      },
      # The chores rail is what makes every board in the house fetch again.
      "ChoreCreditButton" => ->(button, _op) {
        ::ChoreBroadcaster.broadcast_changes!(button.created_by_user)
      },
      "ChoreCompletion"   => ->(completion, _op) {
        chore = completion.chore
        next if chore.nil?

        credited = completion.user
        ::ChoreStreak.rebuild_for!(credited, chore)
        related = (chore.parent_chore if chore.sub_chore?)
        ::ChoreBroadcaster.broadcast_changes!(credited, chore, related: related)
      },
      "ScheduledTrigger"  => ->(schedule, op) {
        ::Jil::Schedule.update(schedule) unless op == :destroyed
        ::Jil::Schedule.broadcast(schedule, op == :destroyed ? :canceled : :updated)
      },
      "Timer"             => ->(timer, op) {
        next if op == :destroyed

        timer.reschedule_fire!
        timer.reschedule_countdown_callbacks!
        timer.broadcast(reason: :updated)
      },
      "User"              => ->(user, _op) { ::AppDevices::HotLinks.nudge(user) },
    }.freeze

    NOTIFY_ACTION = { created: :added, updated: :changed, destroyed: :removed }.freeze

    # Rows whose own "remove" hides them rather than deleting them. Taking one
    # back lands the way removing it by hand does: a cancelled item stays in
    # the calendar's history and stops arming its reminders, a dropped memory
    # leaves the prompt but is still there to be brought back.
    HIDE = {
      "AgendaItem"  => ->(item) {
        item.assign_attributes(status: :cancelled, cancelled_at: Time.current)
      },
      "BuddyMemory" => ->(memory) { memory.status = :dropped },
    }.freeze

    # A date of a series is drawn by its rule. Taken away, the row goes and
    # the rule draws that date again once the exclusion the edit added is put
    # back - cancelling it instead would leave the date empty.
    def hide_for(record)
      return if record.is_a?(::AgendaItem) && record.agenda_schedule_id.present?

      HIDE[record.class.name]
    end

    def revert(effect)
      klass = effect.record_class
      return [:skipped, "Kept the #{effect.title}, it can't be put back"] if klass.nil?

      # Past any default scope: a ticked-off list item is still a row.
      record = klass.unscoped.find_by(klass.primary_key => effect.target_id)
      case effect.op.to_sym
      when :created then take_away(record, effect)
      when :updated then restore(record, effect)
      when :destroyed then bring_back(klass, record, effect)
      end
    end

    # The row a walk would delete for this effect, if it would delete one:
    # created, still as it was left, and not one that hides instead.
    def removing(effect)
      return unless effect.record? && effect.op_created?

      klass = effect.record_class
      record = klass&.unscoped&.find_by(klass.primary_key => effect.target_id)
      return if record.nil? || fired?(record) || hide_for(record)

      record if holds?(record, effect.after)
    end

    def take_away(record, effect)
      return :done if record.nil?
      return [:skipped, fired_note(effect)] if fired?(record)
      return [:skipped, kept_note(record, effect)] unless holds?(record, effect.after)

      record.undo_write = true
      if (hide = hide_for(record))
        hide.call(record)
        record.save!(validate: false)
        refresh(record, :updated)
      else
        record.destroy!
        refresh(record, :destroyed)
      end
      :applied
    end

    def restore(record, effect)
      return [:skipped, "Kept the #{effect.title}, it's gone now"] if record.nil?
      return [:skipped, fired_note(effect)] if fired?(record) && !fired?(effect.before)
      return [:skipped, kept_note(record, effect)] unless holds?(record, effect.after)

      record.assign_attributes(effect.before)
      record.undo_write = true
      record.save!(validate: false)
      refresh(record, :updated)
      :applied
    end

    # A destroyed row is already back when one with its id exists - a redo of
    # an undo that recreated it, or someone who put it back by hand.
    def bring_back(klass, record, effect)
      return :done if record
      if passed?(klass, effect.before)
        return [:skipped, "Skipped the #{effect.title}, its time has passed"]
      end

      record = klass.new(effect.before.slice(*klass.column_names))
      record.undo_write = true
      record.save!(validate: false)
      refresh(record, :created)
      :applied
    end

    # Equal on every column the interaction left, compared the way they were
    # stored. A column the effect never mentioned doesn't count.
    def holds?(record, expected)
      expected = expected.to_h
      ::Undoable.normalize(record.attributes.slice(*expected.keys)) == expected
    end

    # A scheduled fire that already went off was its own background
    # interaction; it stays, and the reply says so.
    def fired?(record_or_attrs)
      if record_or_attrs.is_a?(::ScheduledTrigger)
        record_or_attrs.started_at.present?
      elsif record_or_attrs.is_a?(Hash)
        record_or_attrs.key?("started_at") && record_or_attrs["started_at"].present?
      else
        false
      end
    end

    def passed?(klass, attrs)
      klass == ::ScheduledTrigger && attrs["started_at"].blank? &&
        Time.zone.parse(attrs["execute_at"].to_s)&.past?
    end

    def fired_note(effect)
      "Kept the #{effect.title}, it already went off"
    end

    def kept_note(record, effect)
      answered = record.is_a?(::Prompt) && record.response.present?
      answered &&= effect.after.to_h["response"].blank?
      "Kept the #{effect.title}, #{answered ? "answered" : "changed"} since"
    end

    def refresh(record, op)
      REFRESH[record.class.name]&.call(record, op)
    rescue StandardError => e
      Rails.logger.warn("[Undo::Records] refresh #{record.class.name}##{record.id}: #{e.message}")
    end
  end
end
