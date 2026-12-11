module Familiar
  # Applying an edit_agenda_item change to the RULE rather than to one
  # occurrence of it.
  #
  # Two things send a change here. An occurrence further out than
  # AgendaSchedule::MATERIALIZE_WINDOW has no row of its own, so the rule is
  # the only thing there is to edit; and a move between calendars means the
  # series unless they say otherwise, because changing the one materialized
  # Monday leaves the rule pointing at the old calendar and next Monday is back
  # where it started, and a single request can be both at once.
  #
  # The occurrences follow on their own: AgendaSchedule re-materializes on a
  # name/time/duration/kind change and moves its rows on an agenda change, so
  # everything here is one `update!`. A series on a Google-synced calendar has
  # its master event PATCHed in the same transaction, so a rejection rolls the
  # local change back.
  module AgendaSeriesEdit
    module_function

    def call(payload, ctx)
      schedule = AgendaSchedule.find(payload[:agenda_schedule_id])
      return cancel(schedule, payload, ctx) if payload[:cancelled] == "true"

      attrs = attrs_for(payload, schedule, ctx)
      write!(schedule, attrs) unless attrs.empty?

      { agenda_schedule_id: schedule.id, updated_fields: attrs.keys }
    end

    # Cancelling a series ENDS it at the occurrence they named, exactly as
    # deleting "this and following" does in the app. The ones already past
    # stay, as the history they are.
    def cancel(schedule, payload, ctx)
      from = ctx.resolve_time(payload[:cancel_from])
      raise "which occurrence should the series end at?" if from.nil?

      locked!(schedule) { schedule.cancel_from!(from) }
      { agenda_schedule_id: schedule.id, updated_fields: [:until_on], cancelled_from: from }
    end

    def write!(schedule, attrs)
      google = schedule.agenda.managed_externally?
      locked!(schedule) {
        ActiveRecord::Base.transaction do
          schedule.update!(attrs)
          ::GoogleCalendar::ItemMirror.series_update!(schedule, mirrored(schedule, attrs)) if google
        end
      }
    end

    # Google's master carries its length as a start and an end, and those are
    # only sent alongside a start time, so a length change on its own carries
    # the time it already has.
    def mirrored(schedule, attrs)
      return attrs unless attrs.key?(:duration_minutes) && !attrs.key?(:start_time)

      attrs.merge(start_time: schedule.start_time.strftime("%H:%M"))
    end

    def locked!(schedule, &)
      return if ::GoogleCalendar::ItemMirror.with_write_lock(schedule.agenda, &)

      raise "#{schedule.agenda.name} is busy syncing with Google - try again in a moment"
    end

    def attrs_for(payload, schedule, ctx)
      attrs = {}
      attrs[:name]      = payload[:title]    if payload[:title].present?
      attrs[:location]  = payload[:location] if payload[:location].present?
      # `present?` rather than `presence`: an explicit 0 is "no need to be
      # early", which is a change like any other.
      attrs[:arrive_early_minutes] = payload[:arrive_early].to_i if payload[:arrive_early].present?
      attrs[:travel_by] = payload[:travel_by].to_s if payload[:travel_by].present?
      attrs[:agenda_id] = payload[:agenda_id] if payload[:agenda_id].present?

      # The schedule stores a wall-clock TIME OF DAY, not an instant: `at` names
      # the hour every occurrence starts at, and the dates stay where the rule
      # puts them.
      if payload[:at].present? && (start = ctx.resolve_time(payload[:at]))
        attrs[:start_time] = start.in_time_zone(ctx.user.timezone).strftime("%H:%M")
      end

      becoming = (payload[:kind].presence || schedule.kind).to_s
      attrs[:kind] = becoming if becoming != schedule.kind

      # Only an event has a length. A to-do being made into an event needs one
      # it has never had, and the same 30 minutes add_agenda_item gives a new
      # one; a rule going the other way drops it, or `duration_required_for_event`
      # has nothing to validate against and the column keeps a span the row no
      # longer renders.
      if becoming == "event"
        minutes = payload[:duration].presence&.to_i || schedule.duration_minutes || 30
        attrs[:duration_minutes] = minutes if minutes != schedule.duration_minutes
      elsif schedule.duration_minutes.present?
        attrs[:duration_minutes] = nil
      end

      attrs
    end

    def receipt(result, ctx)
      schedule = AgendaSchedule.find_by(id: result[:agenda_schedule_id])
      name     = schedule&.name || "that series"
      fields   = Array(result[:updated_fields]).map(&:to_s)
      phrase   = Familiar::ReminderPresenter.repeat_phrase(schedule&.recurrence || {})

      if result[:cancelled_from].present?
        from = ctx.resolve_time(result[:cancelled_from]).in_time_zone(ctx.user.timezone)
        return "#{name} is cancelled from #{from.strftime("%a %b %-d")} on ✓"
      end

      return "Moved every #{name} to #{schedule&.agenda&.name} ✓" if fields.include?("agenda_id")
      return "Updated #{name} ✓" unless fields.include?("start_time") && schedule

      "#{name} #{phrase} → #{Familiar::Clock.at(schedule.start_time)} ✓"
    end
  end
end
