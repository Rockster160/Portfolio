# Pulls events from a connected Google calendar into the AgendaItems /
# AgendaSchedules tables.
#
# Initial sync uses `timeMin = today.beginning_of_day` (current day forward
# only — no backfill). Subsequent runs pass `syncToken` and pull deltas.
# Google returns 410 Gone when a syncToken expires (~30d of inactivity);
# we catch that and re-bootstrap with a single full sync (no recursive loop).
class GoogleCalendar::Sync
  # conferenceData entry types. Prefer video — that's what users click to
  # join. Phone-only is a fallback for calendars without a video entry.
  VIDEO_ENTRY_TYPES = %w[video].freeze
  PHONE_ENTRY_TYPES = %w[phone sip].freeze

  # Thread-local key that suppresses AgendaItem#invoke_arcana inside a
  # sync run, AND coalesces per-agenda broadcasts into a single one at the
  # tail. Read by AgendaItem; toggled here.
  SUPPRESS_KEY = :gcal_sync_suppress_invocations

  attr_reader :agenda, :user, :api

  def initialize(agenda)
    @agenda = agenda
    @user = agenda.user
    @account = agenda.google_account
    raise ArgumentError, "Agenda ##{agenda.id} has no google_account — orphan row" if @account.nil?

    @api = ::Oauth::GoogleApi.for_account(@account)
  end

  # Runs an incremental sync if we have a syncToken, otherwise a full sync.
  # Persists the new syncToken on success. Returns a symbol describing the
  # outcome (:ok, :reauth_required, :rebootstrapped).
  # `reason` is recorded on the agenda so the manage page can label a
  # sync as "via webhook" vs "via poll" — useful for debugging at a
  # glance. Defaults to :manual when invoked from the console.
  #
  # The advisory lock dedupes concurrent runs against the same agenda:
  # a webhook delivery and the 15-minute poll cron firing at the same
  # moment both end up here, both reading the same sync_token. With the
  # lock, the second worker waits, then sees the bumped sync_token and
  # short-circuits via etag-skip. Without it, both racewrite the same
  # rows.
  def run!(allow_rebootstrap: true, reason: :manual)
    lock_key = "gcal_sync:agenda:#{@agenda.id}"
    # Use `with_advisory_lock_result` so we can tell "block returned
    # falsy" apart from "we never got the lock." The bare
    # `with_advisory_lock` returns false in both cases, which silently
    # hides "another sync was already running for 30+ seconds."
    result = Agenda.with_advisory_lock_result(lock_key, 30) {
      run_synced(allow_rebootstrap: allow_rebootstrap, reason: reason)
    }
    return :lock_timeout unless result.lock_was_acquired?

    result.result
  end

  private

  def run_synced(allow_rebootstrap:, reason:)
    @deferred_overrides = []      # buffered across pages — see flush_deferred
    @deferred_cancellations = []  # ditto for cancellation handle_cancellation
    @applied_count = 0            # counted across apply_event for the tail invocation
    # Bootstrap = no prior sync_token. Initial connects (or rebootstraps
    # after a Gone) page through potentially hundreds of events, so
    # per-row invocations stay suppressed there. Steady-state
    # incremental syncs touch a handful of rows per webhook/poll, so we
    # let :agenda_item fire normally — spells attuned to it then
    # treat Google-imported items the same as manual creates.
    @bootstrap = @agenda.sync_token.blank?
    # Timezone is per-user, never per-agenda. Storage is UTC truth; display
    # is always in the viewing user's timezone, so the calendar's own
    # timezone is not needed and was a footgun (Google returns the
    # owner-account default, which often disagrees with the calendar's
    # display intent).
    page_token = nil
    sync_token = nil

    # Suppress per-row invocations + per-row Agenda broadcasts for the
    # duration of the sync. We fan out ONE broadcast + ONE :agenda_sync
    # invocation at the tail. Only applies during bootstrap (no prior
    # sync_token) — incremental syncs let the per-row invocations fire so
    # spells treat Google rows the same as manual creates.
    with_suppression(active: @bootstrap) {
      loop do
        response = fetch_page(page_token: page_token)
        return :reauth_required if response.nil?

        apply_page(response)

        sync_token = response[:nextSyncToken].presence || sync_token
        page_token = response[:nextPageToken].presence
        break unless page_token
      end

      flush_deferred_cancellations
      flush_deferred_overrides
    }

    # Persist synced_at on EVERY successful run — even if Google returned
    # no nextSyncToken (rare, e.g. immediately after a full re-sync that
    # paginated to exactly the end). The UI's "Synced X ago" depends on
    # this; don't gate it on sync_token presence.
    @agenda.update!(
      sync_token:  sync_token.presence || @agenda.sync_token,
      synced_at:   ::Time.current,
      sync_reason: reason.to_s,
    )
    @account.clear_reauth_required!
    @agenda.broadcast!
    # Single :agenda_sync invocation at the tail (per-row :agenda_item
    # invocations were suppressed above). Lets spells react to "the
    # calendar just refreshed" without firing once per imported event.
    # Skipped on no-op syncs — Google's webhook + 15-min poll cron
    # generate plenty of empty deltas, no reason to spam attunements.
    if @applied_count.positive?
      sync_data = { agenda_id: @agenda.id, agenda_name: @agenda.name, reason: reason.to_s, applied: @applied_count }
      ::Arcana.invoke(@user, :agenda_sync, sync_data)
    end
    :ok
  rescue ::RestClient::Gone
    # syncToken expired or invalid → bootstrap a full sync exactly once.
    return :gone_loop unless allow_rebootstrap

    @agenda.update!(sync_token: nil)
    run!(allow_rebootstrap: false, reason: reason)
    :rebootstrapped
  rescue ::RestClient::Unauthorized
    mark_reauth_required!
    :reauth_required
  end

  def with_suppression(active: true)
    return yield unless active

    Thread.current[SUPPRESS_KEY] = true
    yield
  ensure
    Thread.current[SUPPRESS_KEY] = nil if active
  end

  def fetch_page(page_token:)
    if @agenda.sync_token.present?
      @api.list_events(
        @agenda.external_id,
        sync_token: @agenda.sync_token,
        page_token: page_token,
      )
    else
      @api.list_events(
        @agenda.external_id,
        time_min:   user_timezone.now.beginning_of_day,
        page_token: page_token,
      )
    end
  end

  # Two-pass per page: process events that DON'T depend on a master first,
  # then overrides for masters we've already seen. If an override's master
  # is on a LATER page, buffer the override into @deferred_overrides; we
  # replay them after pagination finishes, by which point every master
  # has been written.
  def apply_page(payload)
    events = Array(payload[:items])
    primary, overrides = events.partition { |e| e[:recurringEventId].blank? }

    primary.each { |event| apply_event(event) }
    overrides.each do |event|
      master = @agenda.agenda_schedules.find_by(external_uid: event[:recurringEventId])
      if master
        apply_event(event)
      elsif event[:status] == "cancelled"
        @deferred_cancellations << event
      else
        @deferred_overrides << event
      end
    end
  end

  # Final replay pass — overrides whose master arrived on a later page.
  # Anything still without a master is logged for visibility.
  def flush_deferred_overrides
    return if @deferred_overrides.blank?

    @deferred_overrides.each do |event|
      master = @agenda.agenda_schedules.find_by(external_uid: event[:recurringEventId])
      if master
        apply_event(event)
      else
        ::Rails.logger.warn(
          "[GoogleCalendar::Sync] override without master agenda=#{@agenda.id} " \
          "override=#{event[:id]} master=#{event[:recurringEventId]}",
        )
      end
    end
    @deferred_overrides = []
  end

  # Cancellations referencing a master that hadn't been seen yet. Replay
  # after pagination — the master may have been deleted in the same batch
  # (status=cancelled on its own row), in which case we still want the
  # excluded_dates bookkeeping to land.
  def flush_deferred_cancellations
    return if @deferred_cancellations.blank?

    @deferred_cancellations.each do |event|
      handle_cancellation(event)
    rescue ::StandardError => e
      # Same isolation principle as apply_event: one bad cancellation
      # shouldn't sink the rest of the flush, or the synced_at update.
      report_malformed_event!(event, "cancellation #{e.class}: #{e.message}")
    end
    @deferred_cancellations = []
  end

  def apply_event(event)
    return if event[:id].blank?
    if event[:status] == "cancelled"
      handle_cancellation(event)
      @applied_count += 1
      return
    end

    # upsert_* return truthy when they actually persisted a change and
    # falsy when fast_skip short-circuited. Only the truthy case counts
    # toward `:agenda_sync`'s applied total.
    persisted = (
      if event[:recurrence].present?
        upsert_schedule(event)
      elsif event[:recurringEventId].present?
        upsert_override(event)
      else
        upsert_one_off(event)
      end
    )
    @applied_count += 1 if persisted
  rescue ::StandardError => e
    # One bad event must NEVER wedge the whole calendar's sync. Any
    # exception class — RecordInvalid, StatementInvalid, NoMethodError
    # from a malformed payload, ArgumentError from a parse, anything —
    # gets logged + Slack-notified and the loop continues. The
    # alternative (a narrow rescue) means a 500-event calendar can be
    # held hostage by one weird row forever; we just lived that.
    report_malformed_event!(event, "#{e.class}: #{e.message}")
  end

  # Maps a Google event to its AgendaItem status enum.
  #   * Google flags it `tentative` directly → :tentative.
  #   * Connected user's response is `tentative` → :tentative.
  #   * Otherwise → :confirmed (declines + needsAction are surfaced through
  #     metadata.self_response, not the status enum — the UI distinguishes
  #     them with their own treatments).
  # `cancelled` is handled separately by handle_cancellation — by the time
  # we reach this writer the event is confirmed-or-tentative.
  def event_status(event)
    return :tentative if event[:status] == "tentative"
    return :tentative if self_response(event) == "tentative"

    :confirmed
  end

  def self_response(event)
    Array(event[:attendees]).find { |a| a[:self] == true }&.[](:responseStatus)
  end

  # Compact snapshot of who's on the invite, used by the details modal and
  # for badge classes. Stored under the JSONB `metadata` column so we don't
  # need a schema change. Empty hash when the event has no attendees so
  # repeat syncs don't carry stale data forward.
  def attendee_metadata(event)
    attendees = Array(event[:attendees])
    return { attendees: [], organizer: nil, self_response: nil } if attendees.empty?

    org = event[:organizer] || {}
    {
      attendees:     attendees.map { |a| attendee_payload(a) },
      organizer:     org[:email].present? ? { email: org[:email], display_name: org[:displayName], self: !!org[:self] } : nil,
      self_response: self_response(event),
    }
  end

  def attendee_payload(attendee)
    {
      email:           attendee[:email],
      display_name:    attendee[:displayName],
      response_status: attendee[:responseStatus],
      self:            !!attendee[:self],
      organizer:       !!attendee[:organizer],
      optional:        !!attendee[:optional],
    }
  end

  # `status: cancelled` arrives in three shapes:
  #   1. A recurring master is deleted entirely. → destroy the schedule
  #      (cascades override items via dependent: :destroy).
  #   2. A one-off event is deleted. → destroy the item.
  #   3. A single instance of a recurring series is deleted (`recurringEventId`
  #      present, no item materialized). → add the date to the master's
  #      excluded_dates so the phantom no longer regenerates. If we DID
  #      materialize an override row, destroy it too.
  def handle_cancellation(event)
    uid = event[:id]
    sched = @agenda.agenda_schedules.find_by(external_uid: uid)
    return sched.destroy if sched

    item = @agenda.agenda_items.find_by(external_uid: uid)

    # Single-occurrence cancellation — exclude its date on the master so
    # the phantom doesn't regenerate.
    if event[:recurringEventId].present?
      master = @agenda.agenda_schedules.find_by(external_uid: event[:recurringEventId])
      if master.nil?
        # Master is on a later page; replay after pagination finishes.
        @deferred_cancellations << event unless @deferred_cancellations.include?(event)
        return
      end

      occurrence_date = original_start(event)&.to_date
      master.add_excluded_date!(occurrence_date) if occurrence_date
    end

    item&.destroy
  end

  def upsert_schedule(event)
    first_at = (parse_event_start(event)&.in_time_zone(user_timezone) unless all_day_event?(event))
    parsed = ::GoogleCalendar::RRule.translate(event[:recurrence], first_at: first_at)
    # Sub-day frequencies (HOURLY/MINUTELY) — our model has day granularity,
    # so we explicitly skip rather than creating something misleading.
    return if parsed.nil? || parsed[:skip]

    sched = @agenda.agenda_schedules.find_or_initialize_by(external_uid: event[:id])
    return if fast_skip?(sched, event)

    start_at_local = parse_event_start(event)
    # Guard: parse can return nil for malformed dates. Skip the row entirely
    # + Slack so we know about it. Without this, the strftime below
    # NoMethodError's and the entire sync page fails silently.
    return report_malformed_event!(event, "missing start_at") if start_at_local.nil?

    # `start_at_local` is in the EVENT's source timezone (Google's `timeZone`
    # field) — which is frequently not the user's. The schedule's `start_time`
    # column is a wall-clock time-of-day interpreted in the USER's zone by
    # every reader (phantom builder, controller push-to-Google, FE), so
    # convert before pulling HH:MM / to_date. All-day events are already
    # built in user_timezone by parse_event_start, so this is a no-op there.
    start_at_user = start_at_local.in_time_zone(user_timezone)

    all_day = all_day_event?(event)
    # Merge any locally-recorded excluded_dates back into the new recurrence
    # so a Google-edit to the master rule doesn't wipe out per-occurrence
    # cancellations we already know about.
    merged_recurrence = parsed[:recurrence].dup
    existing = sched.persisted? ? sched.excluded_dates.map(&:to_s) : []
    inbound  = Array(merged_recurrence[:excluded_dates]).map(&:to_s)
    union    = (existing + inbound).uniq
    merged_recurrence[:excluded_dates] = union if union.any?
    # Dates the master is telling us about for the first time. Swept AFTER the
    # save below, because a row materialized on one of them is no longer an
    # occurrence of this series and would otherwise sit in the agenda forever.
    newly_excluded = (inbound - existing).filter_map { |d| ::GoogleCalendar::RRule.parse_date_str(d) }

    sched.assign_attributes(
      name:                event_summary(event),
      kind:                :event,
      color:               event_color(event),
      location:            event_location(event),
      notes:               ::GoogleCalendar::HtmlText.to_plain(event[:description]),
      start_time:          all_day ? "00:00" : start_at_user.strftime("%H:%M"),
      duration_minutes:    event_duration_minutes(event, all_day: all_day),
      starts_on:           start_at_user.to_date,
      until_on:            parsed[:until_on],
      occurrence_count:    parsed[:occurrence_count],
      recurrence:          merged_recurrence,
      all_day:             all_day,
      external_etag:       event[:etag],
      external_updated_at: parse_time(event[:updated]),
      metadata:            sched.metadata.to_h.merge(attendee_metadata(event).stringify_keys),
    )
    absorb_one_off!(sched)
    sched.save!
    sched.sweep_excluded!(newly_excluded) if newly_excluded.any?
  end

  # An event keeps its id when it's made to repeat. Its row becomes the first of
  # the series' dates, keeping what people added to it, rather than showing beside
  # them. It gives up the id, which names the whole series from here on.
  def absorb_one_off!(sched)
    item = @agenda.agenda_items.find_by(external_uid: sched.external_uid)
    return if item.nil?
    return item.destroy! if sched.persisted?

    item.assign_attributes(
      sched.slice(:name, :color, :location, :notes, :all_day).merge(
        start_at:            sched.occurrence_start_at(sched.starts_on),
        end_at:              sched.occurrence_end_at(sched.starts_on),
        external_uid:        nil,
        external_etag:       nil,
        external_updated_at: nil,
        locally_modified_at: nil,
      ),
    )
    sched.agenda_items << item
  end

  # The reverse: a series that stopped repeating leaves the one event it now is,
  # on the row that date already had.
  def absorb_series!(event)
    sched = @agenda.agenda_schedules.find_by(external_uid: event[:id])
    return if sched.nil?

    date = parse_event_start(event)&.in_time_zone(user_timezone)&.to_date
    if date && !@agenda.agenda_items.exists?(external_uid: event[:id])
      rows = sched.agenda_items.not_cancelled.where(detached_at: nil)
      rows.find_by(start_at: @agenda.send(:day_range, date))&.update!(
        agenda_schedule:     nil,
        external_uid:        event[:id],
        external_etag:       nil,
        locally_modified_at: nil,
      )
    end
    sched.reload.destroy!
  end

  def upsert_one_off(event)
    absorb_series!(event)
    item = @agenda.agenda_items.find_or_initialize_by(external_uid: event[:id])
    return if fast_skip?(item, event)

    start_at = parse_event_start(event)
    end_at = coerce_end_at(start_at, parse_event_end(event), all_day: all_day_event?(event))
    all_day = all_day_event?(event)
    attrs = {
      name:                event_summary(event),
      kind:                :event,
      color:               event_color(event),
      start_at:            start_at,
      end_at:              end_at,
      location:            event_location(event),
      notes:               ::GoogleCalendar::HtmlText.to_plain(event[:description]),
      all_day:             all_day,
      status:              event_status(event),
      external_etag:       event[:etag],
      external_updated_at: parse_time(event[:updated]),
      metadata:            item.metadata.to_h.merge(attendee_metadata(event).stringify_keys),
    }
    # Google's update is newer than our local edit — accept the inbound
    # change AND clear the local-edit flag so future Google pulls aren't
    # forever blocked by a stale stamp.
    attrs[:locally_modified_at] = nil if item.persisted? && item.locally_modified_at.present?
    item.assign_attributes(attrs)
    item.save!
    # Which application this booking is about, for an interview the company put
    # on his calendar. Stamped on `metadata`, which the merge above preserves
    # and which nothing writes back to Google. See InterviewLink.
    ::InterviewLink.link!(item, user: @agenda.user)
    # apply_event counts an applied row by what this RETURNS, and an applied
    # count of zero skips the single `:agenda_sync` invocation at the tail of
    # the sync. Anything added below has to leave a truthy value behind it.
    true
  end

  # A modified single instance of a recurring series. Google links it to
  # the master via `recurringEventId`; we materialize a detached AgendaItem
  # attached to the parent schedule. Two-pass ordering in apply_page
  # guarantees the master has been processed before we get here within a
  # single sync page.
  def upsert_override(event)
    master = @agenda.agenda_schedules.find_by(external_uid: event[:recurringEventId])
    return unless master # master not synced yet — next pass will pick it up

    start_at = parse_event_start(event)
    end_at = coerce_end_at(start_at, parse_event_end(event), all_day: all_day_event?(event))
    all_day = all_day_event?(event)
    original_start = original_start(event)

    # 1. Match by Google's stable override id when we've seen it before.
    # 2. Else claim a locally-materialized phantom row sitting on the same
    #    occurrence date — the notification + spell overdue-search workers
    #    materialize a master's phantom into a real row at occurrence time
    #    so they can stamp `notified_at` / `ended_fired_at` / show up in
    #    queries, and that row carries no `external_uid`. Claiming it
    #    prevents a duplicate when the override syncs later.
    # 3. Otherwise build fresh.
    item = @agenda.agenda_items.find_by(external_uid: event[:id])
    if item.nil? && plain_occurrence?(master, event, original_start)
      date = original_start.to_date
      return (master.remove_excluded_date!(date) if master.excluded?(date))
    end
    if item.nil? && original_start
      item = master.agenda_items
        .where(external_uid: nil)
        .where(start_at: @agenda.send(:day_range, original_start.in_time_zone(user_timezone).to_date))
        .first
      item&.external_uid = event[:id]
    end
    item ||= @agenda.agenda_items.build(external_uid: event[:id])
    return if fast_skip?(item, event)

    attrs = {
      agenda_schedule:     master,
      kind:                :event,
      name:                event_summary(event) || master.name,
      color:               event_color(event),
      start_at:            start_at,
      end_at:              end_at,
      location:            event_location(event) || master.location,
      notes:               ::GoogleCalendar::HtmlText.to_plain(event[:description]) || master.notes,
      all_day:             all_day,
      status:              event_status(event),
      detached_at:         ::Time.current,
      original_start_at:   original_start,
      external_etag:       event[:etag],
      external_updated_at: parse_time(event[:updated]),
      metadata:            item.metadata.to_h.merge(attendee_metadata(event).stringify_keys),
    }
    attrs[:locally_modified_at] = nil if item.persisted? && item.locally_modified_at.present?
    item.assign_attributes(attrs)
    item.save!

    # The override item is `detached` so it intentionally does NOT suppress
    # the master's phantom on its current date (see Agenda#items_for_range).
    # Without explicitly excluding the ORIGINAL date on the master, both the
    # phantom (at original_start) AND the override (at start_at) render,
    # showing the event twice. Add the original date to excluded_dates so
    # only the override remains visible.
    if original_start
      original_date = original_start.in_time_zone(user_timezone).to_date
      master.add_excluded_date!(original_date)
    end
    true
  end

  # Whether an instance Google sends on its own says nothing the series doesn't,
  # which is what one put back into its series looks like. The rule draws it.
  def plain_occurrence?(master, event, original_start)
    return false if original_start.nil? || event_status(event) != :confirmed

    start_at = parse_event_start(event)
    date = original_start.to_date
    return false unless start_at == master.occurrence_start_at(date)
    return false unless parse_event_end(event) == master.occurrence_end_at(date)

    shown = {
      name:     event_summary(event),
      color:    event_color(event),
      location: event_location(event),
      notes:    ::GoogleCalendar::HtmlText.to_plain(event[:description]),
      all_day:  all_day_event?(event),
    }
    return false if shown.any? { |key, value| value.presence != master.public_send(key).presence }

    people = attendee_metadata(event).as_json
    people.all? { |key, value| value.presence == master.metadata.to_h[key].presence }
  end

  # The date and time in the series an instance stands for, in the person's zone.
  # A cancelled instance carries this and its ids and nothing else, so whether
  # it's an all-day one is read here and not off `start`.
  def original_start(event)
    date = parse_event_date(event.dig(:originalStartTime, :date))
    return user_timezone.local(date.year, date.month, date.day) if date

    parse_time(event.dig(:originalStartTime, :dateTime))&.in_time_zone(user_timezone)
  end

  # Skip the row entirely when either:
  #   * The user locally edited it MORE RECENTLY than Google's reported
  #     `updated` timestamp — our edit is newer, ignore the stale inbound
  #     copy until either Google moves forward past us or the user touches
  #     the row again.
  #   * The etag matches what we last stored — Google is replaying a payload
  #     we already applied.
  def fast_skip?(record, event)
    return false unless record.persisted?

    if record.respond_to?(:locally_modified_at) && record.locally_modified_at.present?
      remote_updated = parse_time(event[:updated])
      return true if remote_updated.nil? || remote_updated <= record.locally_modified_at
    end

    record.external_etag.present? && record.external_etag == event[:etag]
  end

  # ---- field extractors ----

  def event_summary(event)
    event[:summary].presence || "(no title)"
  end

  def event_color(event)
    ::GoogleCalendar::EventColors.hex_for(event[:colorId])
  end

  # Merge Google Meet / video conference link into the location field when
  # there's no explicit address. See VIDEO_ENTRY_TYPES / PHONE_ENTRY_TYPES
  # at the top of the class for ordering rationale.
  def event_location(event)
    explicit = event[:location].presence
    return explicit if explicit

    entries = Array(event.dig(:conferenceData, :entryPoints))
    video = entries.find { |e| VIDEO_ENTRY_TYPES.include?(e[:entryPointType].to_s) && e[:uri].present? }
    return video[:uri] if video

    phone = entries.find { |e| PHONE_ENTRY_TYPES.include?(e[:entryPointType].to_s) && e[:uri].present? }
    return phone[:uri] if phone

    # No typed entry but something has a uri — last-resort fallback.
    entries.find { |e| e[:uri].present? }&.[](:uri)
  end

  # All-day events arrive with `start.date` (YYYY-MM-DD) instead of
  # `start.dateTime`. End is the next day's date (exclusive).
  def all_day_event?(event)
    event.dig(:start, :date).present? && event.dig(:start, :dateTime).blank?
  end

  # All-day: parse the date and interpret midnight IN THE USER'S TZ so
  # `start_at.in_time_zone(user.timezone).to_date` always returns Google's
  # date — regardless of where the calendar / worker / user live.
  # Timed: dateTime MAY or may not include a UTC offset (per RFC3339 +
  # Google's API: "A time zone offset is required unless a time zone is
  # explicitly specified in timeZone."). Parse via the event's per-event
  # `timeZone` field when present, falling back to the user's timezone.
  # We deliberately do NOT consult any per-agenda timezone column —
  # Google's owner-account default frequently disagrees with the
  # calendar's display intent and silently broke parsing for shared /
  # cross-tz calendars.
  def parse_event_start(event)
    if all_day_event?(event)
      d = parse_event_date(event.dig(:start, :date))
      return nil if d.nil?

      user_timezone.local(d.year, d.month, d.day)
    else
      parse_event_dateTime(event[:start])
    end
  end

  def parse_event_end(event)
    if all_day_event?(event)
      d = parse_event_date(event.dig(:end, :date))
      return nil if d.nil?

      user_timezone.local(d.year, d.month, d.day)
    else
      parse_event_dateTime(event[:end])
    end
  end

  def parse_event_dateTime(time_block)
    return nil if time_block.blank?

    raw = time_block[:dateTime].to_s
    return nil if raw.blank?

    zone = ::ActiveSupport::TimeZone[time_block[:timeZone].to_s] || user_timezone
    zone.parse(raw)
  rescue ::ArgumentError
    nil
  end

  # Guarantee end_at is strictly after start_at — otherwise the
  # AgendaItem validation `end_at_after_start_at` raises and the whole
  # sync wedges on the first bad event. Google legitimately sends:
  #   * `end` missing entirely (point-in-time events)
  #   * `end.dateTime` equal to `start.dateTime` (zero-duration)
  #   * `end.date` equal to `start.date` for all-day (zero-day spans)
  # In every degenerate case we pad: 1 day for all-day, 30 min for timed.
  def coerce_end_at(start_at, end_at, all_day:)
    return nil if start_at.nil?
    return end_at if end_at.present? && end_at > start_at

    pad = all_day ? 1.day : 30.minutes
    start_at + pad
  end

  def event_duration_minutes(event, all_day:)
    s = parse_event_start(event)
    e = parse_event_end(event)
    return 60 unless s && e
    return ((e - s) / 60).to_i if all_day

    [((e - s) / 60).to_i, 15].max
  end

  def parse_event_date(value)
    return nil if value.blank?

    ::Date.parse(value.to_s)
  rescue ::ArgumentError
    nil
  end

  def parse_time(value)
    return nil if value.blank?

    ::Time.zone.parse(value.to_s)
  rescue ::ArgumentError
    nil
  end

  def user_timezone
    ::ActiveSupport::TimeZone[@user.timezone] || ::Time.zone
  end

  def mark_reauth_required!
    @account.mark_reauth_required!
  end

  # Skip + log + Slack-notify a single event we can't parse cleanly.
  # Continuing the sync past one bad event is intentional — we don't want
  # one malformed Google payload to wedge the entire calendar.
  def report_malformed_event!(event, reason)
    ::Rails.logger.warn(
      "[GoogleCalendar::Sync] skipping malformed event agenda=#{@agenda.id} " \
      "event=#{event[:id]} reason=#{reason}",
    )
    return unless ::Rails.env.production?

    ::SlackNotifier.notify(
      "GoogleCalendar::Sync skipped event for agenda=#{@agenda.id} " \
      "event=#{event[:id]} reason=#{reason}",
      user: @agenda.user,
    ) rescue nil
    nil
  end
end
