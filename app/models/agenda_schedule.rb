# == Schema Information
#
# Table name: agenda_schedules
#
#  id                    :bigint           not null, primary key
#  all_day               :boolean          default(FALSE), not null
#  arrive_early_minutes  :integer          default(0), not null
#  color                 :string
#  duration_minutes      :integer
#  external_etag         :text
#  external_uid          :text
#  external_updated_at   :datetime
#  invocation_expression :text
#  kind                  :integer          not null
#  location              :string
#  metadata              :jsonb            not null
#  name                  :string           not null
#  notes                 :text
#  occurrence_count      :integer
#  recurrence            :jsonb            not null
#  start_time            :time             not null
#  starts_on             :date             not null
#  travel_by             :string           default("car"), not null
#  travel_nav_address    :string
#  until_on              :date
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  agenda_id             :bigint           not null
#
class AgendaSchedule < ApplicationRecord
  include Castable, Dispellable, TravelBy

  # The calendar sync stamps the ignored columns by itself. The dates the rule
  # drew are the series'; one somebody edited has been detached into a row of
  # its own.
  dispellable label: ->(schedule) { schedule.name },
    ignore: [:external_etag, :external_updated_at],
    owns:   { agenda_items: ->(items) { items.where(detached_at: nil) } }

  # The `start_time` column is a wall-clock time-of-day, NOT a UTC
  # instant. Opt out of AR's `time_zone_aware_attributes` for it —
  # otherwise AR converts "15:00" → UTC using the current Time.zone
  # (with summer DST applied for write) and back via Jan 1, 2000 (always
  # MST for Denver, no DST) → 1-hour shift on every read during DST.
  # Whatever the writer puts in is what the reader gets out, period.
  self.skip_time_zone_conversion_for_attributes = [:start_time]

  KINDS = [:task, :event, :invocation].freeze
  # The rule vocabulary itself lives in Recurrence, which owns the matching and
  # is shared with FamiliarReminder. Re-exported here because callers (the edit
  # modal's option lists, Arcana, specs) have always read them off this class.
  FREQUENCIES  = Recurrence::FREQUENCIES
  WEEKDAY_KEYS = Recurrence::WEEKDAY_KEYS
  CUSTOM_UNITS = Recurrence::CUSTOM_UNITS
  # Forward-looking window for materializing upcoming occurrences into
  # real rows. Anything further out stays a phantom — the periodic worker
  # rolls the window forward each tick. Past occurrences keep their
  # materialized row (they're history) — we never destroy them after the
  # fact.
  #
  # The window has to be wide enough that derived Vows (e.g.
  # "fire 5 minutes before this event") get created with a future
  # execute_at: AgendaItem creation fires :agenda_item, which runs the
  # attuned spell, which calls Universal.vow_for to compute
  # execute_at = start_at + offset. If the item materializes too close to
  # start_at, the derived vow fires immediately at event-start.
  MATERIALIZE_WINDOW = 30.hours

  enum :kind, { task: 0, event: 1, invocation: 2 }

  # 50-year horizon for resolving occurrence_count → until_on. Plenty for any
  # realistic schedule and bounded so a bad rule can't loop forever.
  OCCURRENCE_SCAN_CAP = Recurrence::OCCURRENCE_SCAN_CAP

  before_save :sync_until_on_from_occurrence_count, if: -> { occurrence_count.present? }
  # Not for a series a dispel brings back: its occurrences come back after it
  # with their own ids, and drawing fresh ones first would double every date.
  after_save :materialize_upcoming!,
    if:     :saved_change_affecting_materialization?,
    unless: -> { dispel_write && previously_new_record? }
  # A series that moves calendar takes its occurrences with it. Not part of
  # `saved_change_affecting_materialization?` because re-materializing is the
  # wrong tool: the rows are correct, they are just filed under the old
  # calendar, and rebuilding them would throw away any per-occurrence edits.
  #
  # It lived in AgendaItemsController#apply_agenda_move! as two lines that had
  # to be remembered together, and the second caller (the familiar's edit_agenda_item talent)
  # is what makes that a liability - a move that updates the rule alone puts
  # the series back on the old calendar the moment it materializes again, and
  # a DISPEL of the move does it too.
  after_save :move_items_with_series!, if: :saved_change_to_agenda_id?
  after_commit :invoke_arcana, on: [:create, :update]
  after_commit :broadcast_agenda_refresh, on: [:create, :update]

  belongs_to :agenda
  has_many :agenda_items, dependent: :destroy
  # Each person's own reminder for every date of it.
  has_many :reminders, class_name: "AgendaReminder", dependent: :destroy, inverse_of: :agenda_schedule

  validates :name, presence: true
  validates :start_time, presence: true
  validates :starts_on, presence: true
  validates :occurrence_count, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :duration_required_for_event
  validate :freq_valid

  delegate :user, to: :agenda

  # Color cascades from the schedule down to its items; falls back to the
  # parent agenda's color when the schedule doesn't have one set.
  def display_color
    color.presence || agenda.color.presence || Agenda::DEFAULT_COLOR
  end

  # Serialized snapshot of EVERYTHING the edit modal needs to prefill the
  # series view of an item — recurrence rule, start/duration/all-day,
  # content fields, and identity. Emitted as `data-schedule` on rendered
  # items so the JS can hydrate without an extra round-trip. Stays in
  # sync with what `agenda_items_controller#explicit_schedule_params`
  # accepts, so the edit-modal payload round-trips cleanly.
  def serialize_for_edit
    {
      id:                    id,
      kind:                  kind,
      name:                  name,
      freq:                  freq,
      by_day:                Array(recurrence_data[:by_day]),
      by_month_day:          Array(recurrence_data[:by_month_day]).map(&:to_i),
      interval:              recurrence_data[:interval]&.to_i,
      unit:                  recurrence_data[:unit],
      by_set_pos:            recurrence_data[:by_set_pos]&.to_i,
      starts_on:             starts_on&.iso8601,
      until_on:              until_on&.iso8601,
      occurrence_count:      occurrence_count,
      start_time:            start_time&.strftime("%H:%M"),
      duration_minutes:      duration_minutes,
      all_day:               all_day,
      color:                 color,
      location:              location,
      travel_nav_address:    travel_nav_address,
      arrive_early_minutes:  arrive_early_minutes,
      travel_by:             travel_by,
      notes:                 notes,
      invocation_expression: invocation_expression,
      metadata:              metadata,
    }.compact
  end

  # Snapshot of everything the FE needs to (a) expand this schedule into
  # phantom occurrences for any date locally, and (b) render those phantoms
  # with the same fidelity as a server-rendered seed. Consumed by
  # AgendaSyncController#bootstrap / #delta.
  #
  # Distinct from serialize_for_edit, which is shaped for prefilling the
  # series edit form. This shape adds `agenda_id` for client-side perm
  # scoping, `excluded_dates` as ISO strings (so the JS expander can skip
  # them without a Ruby roundtrip), and `updated_at` for delta race guards.
  def serialize_for_client
    {
      id:                    id,
      agenda_id:             agenda_id,
      kind:                  kind,
      name:                  name,
      notes:                 notes,
      location:              location,
      travel_nav_address:    travel_nav_address,
      color:                 color,
      check_ink:             AgendaInk.on(display_color),
      all_day:               all_day,
      timezone:              user.timezone,
      start_time:            start_time&.strftime("%H:%M"),
      duration_minutes:      duration_minutes,
      arrive_early_minutes:  arrive_early_minutes,
      travel_by:             travel_by,
      invocation_expression: invocation_expression,
      metadata:              metadata,
      starts_on:             starts_on&.iso8601,
      until_on:              until_on&.iso8601,
      occurrence_count:      occurrence_count,
      freq:                  freq,
      interval:              recurrence_data[:interval]&.to_i,
      unit:                  recurrence_data[:unit],
      by_day:                Array(recurrence_data[:by_day]),
      by_month_day:          Array(recurrence_data[:by_month_day]).map(&:to_i),
      by_set_pos:            recurrence_data[:by_set_pos]&.to_i,
      excluded_dates:        excluded_dates.map(&:iso8601).sort,
      updated_at:            updated_at&.to_i,
    }
  end

  # Schedules whose effective window overlaps [from..to]: started by `to` AND
  # not ended before `from`.
  scope :active_between, ->(from, to) {
    where(starts_on: ..to.to_date).where("until_on IS NULL OR until_on >= ?", from.to_date)
  }

  def freq
    recurrence_rule.freq
  end

  def recurrence_data
    (recurrence || {}).with_indifferent_access
  end

  # The pattern, as the shared matcher. Not memoized for the same reason
  # `excluded_dates` isn't: reload() doesn't clear plain ivars, so a cached one
  # would outlive a refresh-from-DB and answer from the old rule.
  def recurrence_rule
    Recurrence.new(recurrence_data, starts_on: starts_on, until_on: until_on)
  end

  # Not memoized: reload() doesn't clear non-AR ivars, so a stale @set
  # would survive a refresh-from-DB. The set is small enough that
  # recomputing on every call is fine.
  def excluded_dates
    recurrence_rule.excluded_dates
  end

  # Adding a date to excluded_dates always means "no more phantom on this
  # date" — whether the caller was the destroy controller, a Google sync
  # mirroring an upstream cancellation, or a series edit shifting the tail.
  # `sweep_materialized_on!` cancels any *non-detached* row on that date
  # (leftover phantoms that Arcana workers materialized ahead of time) so the
  # agenda list, carryover, and derived Vows ("fire 45m
  # before") don't survive as ghosts. Detached overrides are skipped — they
  # represent an explicit user/Google-driven modification and are handled
  # by their own code paths (`handle_cancellation` destroys them directly,
  # `cancel_occurrence!` cancels self via its trailing update!).
  # AgendaItem's after_update_commit purges the pending invocations when the
  # status flips.
  def add_excluded_date!(date)
    target = date.to_date
    next_set = excluded_dates + [target]
    transaction {
      update!(recurrence: recurrence_data.merge(excluded_dates: next_set.map(&:to_s)).to_h)
      sweep_materialized_on!(target)
    }
  end

  def remove_excluded_date!(date)
    next_set = excluded_dates - [date.to_date]
    update!(recurrence: recurrence_data.merge(excluded_dates: next_set.map(&:to_s)).to_h)
  end

  # The same invariant as `add_excluded_date!`, for the writer that sets the
  # whole list at once instead of one date at a time.
  #
  # Google sync merges the master's inbound EXDATEs into `recurrence` and calls
  # `save!` directly (GoogleCalendar::Sync#upsert_schedule), so a date can enter
  # excluded_dates with a row already materialized on it and nothing cancels
  # that row — it survives as an occurrence of a series that no longer has one.
  # Detached overrides are still skipped, which is what keeps the ordinary
  # Google shape safe: a modified instance arrives as an EXDATE on the master
  # PLUS its own detached event, and that pairing is correct rather than a ghost.
  def sweep_excluded!(dates)
    Array(dates).each { |date| sweep_materialized_on!(date) }
  end

  def excluded?(date)
    excluded_dates.include?(date.to_date)
  end

  # Safe wrapper for one-off use: returns nil if the date doesn't match, is
  # excluded, or already has a materialized row. Issues ONE query to check for
  # an existing row — don't call this inside a date-range loop; use Agenda's
  # bulk items_for_range path instead (which does set-based deduping).
  def phantom_for(date)
    return nil unless matches?(date)
    return nil if agenda_items.exists?(start_at: agenda.send(:day_range, date))

    build_phantom(date)
  end

  # Build an in-memory phantom AgendaItem for the given date. Caller is responsible
  # for confirming `matches?(date)` and that no real row already covers that date —
  # see Agenda#items_for_range for the bulk-safe usage.
  # Carries the schedule's `all_day` flag onto the phantom so the renderer
  # (and the edit modal's data attributes) treat it the same as a
  # materialized all-day row.
  def build_phantom(date)
    AgendaItem.new(
      agenda:                agenda,
      agenda_schedule:       self,
      kind:                  kind,
      start_at:              occurrence_start_at(date),
      end_at:                occurrence_end_at(date),
      all_day:               all_day,
      name:                  name,
      notes:                 notes,
      location:              location,
      travel_nav_address:    travel_nav_address,
      arrive_early_minutes:  arrive_early_minutes,
      travel_by:             travel_by,
      color:                 color,
      invocation_expression: invocation_expression,
      metadata:              metadata,
    ).tap { |item| item.phantom = true }
  end

  # Pure in-memory check. Never hits the DB.
  def matches?(date)
    recurrence_rule.matches?(date)
  end

  # Recurrence-rule match WITHOUT the until_on bound. Used by
  # sync_until_on_from_occurrence_count to walk the rule without recursing
  # through until_on (which we're about to derive).
  def matches_recurrence_rule?(date)
    recurrence_rule.matches_rule?(date)
  end

  # When the user picks "stop after N occurrences", we resolve that to a
  # concrete `until_on` date at save time so all subsequent matches checks
  # are simple date comparisons rather than walks of the rule.
  def sync_until_on_from_occurrence_count
    return if occurrence_count.blank? || occurrence_count.to_i <= 0

    self.until_on = recurrence_rule.date_of_occurrence(occurrence_count)
  end

  # Ends the rule the day before `cutoff_date`. A Google series has its
  # upstream rule cut FIRST, so a rejection leaves both copies as they were
  # rather than ours ending while Google's carries on forever.
  def truncate_before!(cutoff_date)
    if agenda.managed_externally? && external_uid.present?
      ::GoogleCalendar::ItemMirror.series_truncate!(self, cutoff_date)
    end
    update!(occurrence_count: nil, until_on: cutoff_date - 1)
  end

  # Calls the series off from the occurrence starting at `start_at`: that one
  # and every one after it stop, and everything before stays. Rows already
  # drawn from then on are cancelled rather than destroyed so their history
  # survives; views filter them out through `not_cancelled`.
  def cancel_from!(start_at)
    truncate_before!(start_at.in_time_zone(user.timezone).to_date)
    # One at a time, so open pages hear of each and whatever was timed from it is called off.
    agenda_items.not_cancelled.where(start_at: start_at..).find_each { |item|
      item.update!(status: :cancelled, cancelled_at: Time.current)
    }
  end

  # Back-compat alias. Older callsites (controller + specs) expected a
  # destroy-and-recreate; we now upsert in materialize_upcoming! so the
  # same materialized rows survive a schedule edit, keeping their IDs +
  # any per-item state (vows FKs, item-only metadata keys
  # the user diverged from the schedule on).
  def regenerate_future!
    materialize_upcoming!
  end

  # The wall-clock time-of-day a given occurrence lands on, materialized in
  # the user's timezone. `start_time` is the single source of truth across
  # every write path (user edits via the series modal stamp it directly,
  # Google sync rewrites it from the master DTSTART on every pull), so
  # phantoms always render at the column's value. Materialized rows carry
  # their own per-instance `start_at` and are not affected.
  def occurrence_start_at(date)
    user_zone.local(date.year, date.month, date.day, start_time.hour, start_time.min)
  end

  def occurrence_end_at(date)
    return nil unless event?
    return nil if duration_minutes.blank?

    # Whole days on the calendar, which a clock change makes shorter or longer than 24 hours.
    return occurrence_start_at(date + (duration_minutes / 1440)) if all_day? && (duration_minutes % 1440).zero?

    occurrence_start_at(date) + duration_minutes.minutes
  end

  # Materialize occurrences (all kinds — task, event, invocation) whose
  # start_at falls inside the next MATERIALIZE_WINDOW. Past occurrences
  # are kept as history; anything further out stays phantom until it
  # rolls into the window. Callers: (1) the after_save hook below, when a
  # schedule's rule/start changes, (2) ProphecyWorker on its periodic
  # tick. Events get end_at + all_day from the schedule; tasks/invocations
  # leave end_at nil.
  def materialize_upcoming!(through: MATERIALIZE_WINDOW.from_now)
    now = Time.current
    from_date = now.in_time_zone(user.timezone).to_date
    to_date = through.in_time_zone(user.timezone).to_date

    # Key existing non-detached items by logical date. start_time may have
    # just changed, so don't match on start_at directly — match on the
    # date the occurrence belongs to. Lower bound is the START of today
    # in the user's zone (not `now`), so a series-edit lands on today's
    # already-started occurrence too — otherwise an event at 7pm flipped
    # to all-day at 10pm keeps its old 7pm/60min shape because the scan
    # filtered it out. Unbounded forward: items already materialized stay
    # updated regardless of window.
    today_start = from_date.in_time_zone(user.timezone).beginning_of_day
    existing_by_date = agenda_items
      .where(start_at: today_start..)
      .where(detached_at: nil)
      .order(:start_at)
      .each_with_object({}) { |item, h|
        d = item.start_at.in_time_zone(user.timezone).to_date
        h[d] ||= item
      }

    # Propagate metadata per-key only where the item still matches the
    # OLD schedule value (i.e. user hadn't locally diverged). Worker
    # ticks (no saved_change) leave existing item metadata alone.
    old_meta, new_meta = saved_change_to_metadata || [nil, nil]

    # Update-or-destroy existing materialized rows. Stale dates (no
    # longer matching the rule) get dropped; matching dates get every
    # field synced from the schedule.
    existing_by_date.each do |date, item|
      if matches?(date)
        attrs = base_item_attrs(date)
        attrs[:metadata] = merged_metadata_for(item.metadata, old_meta, new_meta)
        item.update!(attrs)
      else
        item.destroy!
      end
    end

    # Create occurrences rolling into the window that don't have a
    # materialized row yet. Skip dates already handled above. We allow
    # `occurrence_start < now` for today specifically — a user flipping
    # today's event to all-day mid-day expects today's row to exist with
    # the new shape, not "next year only". For all other dates we keep
    # the "must be in the future window" gate so worker ticks don't
    # backfill ancient occurrences.
    (from_date..to_date).each do |date|
      next unless matches?(date)
      next if existing_by_date.key?(date)

      occurrence_start = occurrence_start_at(date)
      next if occurrence_start > through
      next if date != from_date && occurrence_start < now

      attrs = base_item_attrs(date)
      attrs[:metadata] = metadata
      agenda_items.create!(attrs)
    end
  end

  private

  # Mirrors AgendaItem#invoke_arcana so spells attuned to
  # `:agenda_schedule` can react to lifecycle changes. The metadata-only
  # short-circuit keeps Arcana-side metadata writes (travel-time caching)
  # from re-running the schedule's spell.
  #
  # Reaches everyone the calendar is visible to, and carries `mine` / `owner`
  # in the same spelling an item does — see Agenda#invocation_viewers. A
  # recurring thing on a partner's calendar is on the day exactly as much as a
  # one-off is, so there was never a reason for the series to be the half that
  # stayed invisible.
  def invoke_arcana
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]
    return if metadata_only_change?

    action = saved_change_to_id? ? :created : :updated

    agenda.invocation_viewers.each { |viewer|
      # Same single-mutable-payload caveat as AgendaItem: `with_arcana_attrs`
      # returns `self`, and it holds only because matched spells execute inline.
      attrs = { action: action }.merge(agenda.arcana_viewer_attrs(viewer))
      ::Arcana.invoke(viewer, :agenda_schedule, with_arcana_attrs(attrs))
    }
  end

  # Same reason as AgendaItem#broadcast_agenda_refresh: an open Agenda repaints
  # off this broadcast, and a series is where the OCCURRENCES come from — the
  # week and month views draw phantoms straight off the rule. A repeat added by
  # the familiar whose first occurrence falls outside the 30-hour materialize window
  # has no row to announce itself, so without this the page shows nothing at
  # all until the tab is focused.
  def broadcast_agenda_refresh
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]
    return if metadata_only_change?

    agenda.broadcast!
  end

  # See AgendaItem#metadata_only_change? — same rationale: skip refire on
  # no-op commits and on Arcana-side metadata-only writes.
  def metadata_only_change?
    return true if saved_changes.empty?

    (saved_changes.keys - ["metadata", "updated_at"]).empty? && saved_change_to_metadata?
  end

  # `update_all` on purpose: AgendaItem#broadcast_agenda_change! would fire once
  # per occurrence, and callers fan out a single Agenda.broadcast_changes! for
  # both calendars instead.
  def move_items_with_series!
    agenda_items.where.not(agenda_id: agenda_id).update_all(agenda_id: agenda_id, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  def saved_change_affecting_materialization?
    saved_change_to_starts_on? || saved_change_to_until_on? ||
      saved_change_to_recurrence? || saved_change_to_start_time? ||
      saved_change_to_kind? || saved_change_to_name? ||
      saved_change_to_invocation_expression? ||
      saved_change_to_duration_minutes? || saved_change_to_all_day? ||
      saved_change_to_location? || saved_change_to_travel_nav_address? ||
      saved_change_to_color? ||
      saved_change_to_notes? || saved_change_to_arrive_early_minutes? ||
      saved_change_to_travel_by? ||
      saved_change_to_metadata? ||
      previously_new_record?
  end

  def base_item_attrs(date)
    {
      agenda:                agenda,
      kind:                  kind,
      name:                  name,
      start_at:              occurrence_start_at(date),
      end_at:                occurrence_end_at(date),
      all_day:               all_day,
      color:                 color,
      notes:                 notes,
      location:              location,
      travel_nav_address:    travel_nav_address,
      arrive_early_minutes:  arrive_early_minutes,
      travel_by:             travel_by,
      invocation_expression: invocation_expression,
    }
  end

  # Per-key metadata propagation: schedule wins only where the item still
  # matches the OLD schedule value. Lets a spell that locally cached a
  # different value on the item survive schedule edits to other keys.
  # No saved_change_to_metadata → no metadata changes to propagate.
  def merged_metadata_for(item_meta, old_meta, new_meta)
    return item_meta if old_meta.nil? && new_meta.nil?

    merged = item_meta.dup
    old_meta ||= {}
    new_meta ||= {}
    (old_meta.keys | new_meta.keys).each do |key|
      next unless merged[key] == old_meta[key]

      if new_meta.key?(key)
        merged[key] = new_meta[key]
      else
        merged.delete(key)
      end
    end
    merged
  end

  def user_zone
    ActiveSupport::TimeZone[user.timezone] || Time.zone
  end

  def sweep_materialized_on!(date)
    day_start = user_zone.local(date.year, date.month, date.day).beginning_of_day
    day_end   = user_zone.local(date.year, date.month, date.day).end_of_day
    agenda_items
      .not_cancelled
      .where(detached_at: nil)
      .where(start_at: day_start..day_end)
      .find_each { |item| item.update!(status: :cancelled, cancelled_at: ::Time.current) }
  end

  def duration_required_for_event
    return unless event?

    errors.add(:duration_minutes, "is required for events") if duration_minutes.blank? || duration_minutes <= 0
  end

  def freq_valid
    return if recurrence_data[:freq].blank?

    errors.add(:recurrence, "freq must be one of #{FREQUENCIES.join(", ")}") unless recurrence_rule.valid_freq?
  end
end
