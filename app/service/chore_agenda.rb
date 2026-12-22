# Puts each chore marked "Show on Agenda" on a calendar as one all-day event, on
# the day it is next due.
#
# Which calendar follows who the chore is for. One assigned to someone goes on
# their own calendar, whatever its sharing. One nobody is assigned goes, when it
# is the household's, on the calendar the household picked as its own
# (`ChoreHousehold#agenda`), and nowhere when none is picked; when it is
# personal, on every member's own, each at the day it is due for them, since
# each of them keeps their own cycle.
#
# The entries are derived: `sync!` works out what every calendar should hold for
# a household and makes the rows match, so any run puts right whatever an
# earlier one missed. The one write that goes the other way is a person moving
# an entry to another day, which `reschedule!` turns into the chore's Due Date.
module ChoreAgenda
  module_function

  WRITING_KEY = :chore_agenda_writing

  # How far back a missed day is still the one it waits on, and how far ahead a
  # schedule is searched for its next day.
  LOOKBACK_DAYS = 60
  LOOKAHEAD_DAYS = 366

  def enqueue(household_id)
    return if household_id.blank?

    ::ChoreAgendaSyncWorker.perform_async(household_id)
  end

  # For a change that only matters when the household has a chore on a
  # calendar at all, which most never do.
  def enqueue_if_shown(household_id)
    return if household_id.blank?
    return unless ::Chore.active.exists?(chore_household_id: household_id, show_on_agenda: true)

    enqueue(household_id)
  end

  # Every household with a chore on a calendar, or entries still to take off.
  def enqueue_everywhere
    with_chores = ::Chore.active.where(show_on_agenda: true).distinct.pluck(:chore_household_id)
    with_entries = ::Chore.where(id: ::AgendaItem.where.not(chore_id: nil).select(:chore_id))
    (with_chores + with_entries.distinct.pluck(:chore_household_id)).uniq.each { |id| enqueue(id) }
  end

  # The sync's own writes, which the calendar must not read as a person moving
  # an entry.
  def writing
    previous = ::Thread.current[WRITING_KEY]
    ::Thread.current[WRITING_KEY] = true
    yield
  ensure
    ::Thread.current[WRITING_KEY] = previous
  end

  def writing? = !!::Thread.current[WRITING_KEY]

  def sync!(household)
    wanted = placements(household)
    existing = ::AgendaItem.where(chore_id: household.chores.select(:id)).to_a

    writing {
      existing.each { |item|
        item.destroy! unless wanted.key?([item.chore_id, item.agenda_id])
      }
      by_key = existing.index_by { |item| [item.chore_id, item.agenda_id] }
      wanted.each { |key, (chore, agenda, date)| place!(by_key[key], chore, agenda, date) }
    }
  end

  # { [chore_id, agenda_id] => [chore, agenda, date] } for everything that
  # should be on a calendar.
  def placements(household)
    chores = household.chores.active.where(show_on_agenda: true).includes(:parent_chore)
    members = household.members.to_a

    chores.each_with_object({}) { |chore, wanted|
      spots(chore, household, members).each { |agenda, user|
        date = due_on(chore, user)
        wanted[[chore.id, agenda.id]] ||= [chore, agenda, date] if date
      }
    }
  end

  # [calendar, person whose cycle dates it] for each place the chore shows.
  def spots(chore, household, members)
    shared = (chore.parent_chore || chore).share_household?
    assignee = chore.assigned_to_user if chore.assigned?
    if assignee
      agenda = own_agenda(assignee)
      return [[agenda, assignee]] if agenda
      # An assignee with no calendar of their own still sees the household's.
      return household_spot(household, assignee) if shared

      return []
    end
    return household_spot(household, nil) if shared

    members.filter_map { |user|
      agenda = own_agenda(user)
      [agenda, user] if agenda
    }
  end

  def household_spot(household, user)
    agenda = household.agenda
    return [] if agenda.nil? || agenda.managed_externally?

    [[agenda, user || agenda.user]]
  end

  # A person's own calendar: the default they picked when it is theirs, or else
  # the first they own. Never one shared in to them, or a chore of theirs would
  # land on someone else's, and never one Google keeps, which would send it there.
  def own_agenda(user)
    owned = ::Agenda.where(user_id: user.id, source: :user).order(:sort_order, :id)
    preferred = ::AgendaPreference.find_by(user_id: user.id)&.default_agenda_id
    owned.find_by(id: preferred) || owned.first
  end

  # The chore-day it is next due for `user`. A Due Date set on it wins, past or
  # future, until it is done after it; otherwise the first day its schedule
  # comes round since it was last done, which stays on a day that was missed
  # until it is done or moved. Nil when nothing says when, like a single task
  # without a date or a follower whose chore hasn't been done since.
  #
  # The Due Date itself is only cleared at the 4am rollover, so a chore done
  # this afternoon still carries it; reading it as spent moves the entry on
  # now rather than in the morning.
  def due_on(chore, user)
    done = completions(chore, user)
    if chore.marked_due? && !done.exists?(["completed_at > ?", chore.marked_due_at])
      return ::ChoreDay.current(user, at: chore.marked_due_at)
    end
    return chore.starts_on if chore.one_off? && !chore.scheduled?
    return nil unless chore.scheduled?

    last = done.maximum(:day_key)
    return chore.relative_due_on(user, last_completed_day: last) if chore.relative?
    return follower_due_on(chore, user, last) if chore.after_chore?

    today = ::ChoreDay.current(user)
    first = last ? last + 1 : ::ChoreDay.current(user, at: chore.created_at)
    from = [first, today - LOOKBACK_DAYS].max
    (from..(today + LOOKAHEAD_DAYS)).find { |date|
      chore.matches_day?(date, user, last_completed_day: last)
    }
  end

  # Due once the chore it follows has been done after it last was.
  def follower_due_on(chore, user, last)
    anchor_day = chore.lookup_anchor_last_day(user)
    return nil if anchor_day.nil?
    return nil if last && last >= anchor_day

    chore.after_chore_due_on_for(anchor_day)
  end

  # Everyone's doings that count for `user`. Letting a day go counts too: the
  # entry moves on to the next one either way.
  def completions(chore, user)
    owner = chore.parent_chore || chore
    scope = ::ChoreCompletion.where("chore_id = :id OR parent_chore_id = :id", id: chore.id)
    scope.where(user_id: owner.cooldown_scope_user_ids(user))
  end

  def place!(item, chore, agenda, date)
    zone = ::ActiveSupport::TimeZone[agenda.user.timezone] || ::Time.zone
    starts = zone.local(date.year, date.month, date.day)
    attrs = {
      name:     chore.name,
      kind:     :event,
      all_day:  true,
      start_at: starts,
      end_at:   zone.local((date + 1).year, (date + 1).month, (date + 1).day),
      status:   :confirmed,
      color:    agenda.chore_color,
    }
    return ::AgendaItem.create!(attrs.merge(agenda: agenda, chore: chore)) if item.nil?

    item.assign_attributes(attrs)
    item.save! if item.changed?
  end

  # A person moved a chore's entry: the day it landed on becomes the chore's
  # Due Date, as if they had set it on the chore.
  def reschedule!(item)
    chore = item.chore
    return if chore.nil? || chore.archived?

    user = item.agenda.user
    date = item.occurrence_date
    # Today is the moment, as marking it due does, so something already done
    # earlier today doesn't count as done after it.
    today = date == ::ChoreDay.current(user)
    chore.update!(marked_due_at: today ? ::Time.current : ::ChoreDay.starts_at(date, user))
  end
end
