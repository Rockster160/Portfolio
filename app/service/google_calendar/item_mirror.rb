# Writing a change to a Google-synced calendar back to Google, for every
# caller that changes one: the calendar UI and the familiar's `edit_agenda_item`.
#
# Google is written FIRST and the local row only after it accepts, so a
# rejection leaves the two sides agreeing with each other. Every write that
# Google refuses raises `Failed` with a message fit to show the person; the
# caller leaves the local row alone when it does.
module GoogleCalendar::ItemMirror
  class Failed < StandardError; end

  module_function

  # The same advisory lock GoogleCalendar::Sync takes, so a write here can't
  # interleave with a sync of the same calendar. Local calendars need no lock
  # and just run the block. Handles up to two distinct Google agendas (a move
  # between two of them), always acquired in id order so two opposite moves
  # can't deadlock.
  #
  # Returns false when a lock couldn't be had within 30 seconds (a sync that
  # is genuinely taking that long), and something truthy otherwise. The
  # `_result` variant of the gem is used because the bare one can't tell "the
  # block returned falsy" from "timed out".
  def with_write_lock(*agendas, &block)
    ids  = agendas.compact.select(&:managed_externally?).map(&:id).uniq.sort
    keys = ids.map { |id| "gcal_sync:agenda:#{id}" }
    return block.call || true if keys.empty?

    acquire_locks(keys, block)
  end

  def acquire_locks(remaining, block)
    return block.call || true if remaining.empty?

    inner_acquired = nil
    result = Agenda.with_advisory_lock_result(remaining.first, 30) {
      inner_acquired = acquire_locks(remaining[1..], block)
    }
    return false unless result.lock_was_acquired?

    inner_acquired
  end

  # `belongs_to :google_account, optional: true` lets an externally-managed
  # agenda exist with no account (a hard-deleted account, prod data copied
  # into dev without its google_accounts row). Raised as the same failure the
  # upstream rejections use, rather than a NoMethodError.
  def assert_account!(agenda)
    return if agenda.google_account.present?

    raise Failed, "This calendar isn't connected to Google right now. " \
                  "Reconnect it from Manage Agendas to make changes."
  end

  def insert!(agenda, google_attrs)
    assert_account!(agenda)
    agenda.google_account.api.insert_event(agenda.external_id, google_attrs)
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] insert failed agenda=#{agenda.id} #{e.class}: #{e.message}",
    )
    raise Failed, error_message(e, "create the event")
  end

  # The attributes to write locally for an edit of one row or occurrence,
  # after the same edit has been PATCHed to Google. Captures the response
  # etag so the next sync skips the row through the etag fast path.
  #
  # Color is the one exception: a local-only override stored in
  # `local_color`, so `color` is translated to it and never sent to Google.
  #
  # An occurrence with no Google id of its own yet (a phantom, or a row the
  # schedule drew locally) is PATCHed through the instance id Google holds
  # for that date, and keeps it, so the override the next sync brings down
  # lands on this row rather than beside it.
  def occurrence_attrs!(item, attrs)
    local_attrs, google_attrs = ::GoogleCalendar::EventWriter.translate(attrs)
    if google_attrs.any?
      event_id = item.external_uid.presence || occurrence_id!(item)
      patched  = patch!(item, event_id, google_attrs)
    end
    attrs = attrs.except(:color).merge(local_attrs)
    attrs[:external_uid] = event_id if event_id.present? && item.external_uid.blank?
    # Compared against by the sync when deciding whether to overwrite - see
    # GoogleCalendar::Sync#fast_skip?.
    attrs[:locally_modified_at] = ::Time.current
    # Without Google's own etag the next sync sees a stale one and falls
    # through to the timestamp comparison every time.
    if patched.is_a?(::Hash)
      attrs[:external_etag] = patched[:etag] if patched[:etag].present?
      updated = Time.zone.parse(patched[:updated].to_s) if patched[:updated].present?
      attrs[:external_updated_at] = updated if updated
    end
    attrs
  end

  def patch!(item, event_id, google_attrs)
    assert_account!(item.agenda)
    item.agenda.google_account.api.patch_event(item.agenda.external_id, event_id, google_attrs)
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] patch failed agenda=#{item.agenda.id} uid=#{event_id} " \
      "#{e.class}: #{e.message}",
    )
    raise Failed, error_message(e, "save your changes")
  end

  # Takes one row off Google: the one occurrence of a Google series, or the
  # whole event for anything else Google holds. Keyed on the SCHEDULE being
  # Google's rather than on the row repeating, because a row moved here from
  # a local series keeps its local schedule and is a one-off upstream.
  def remove!(item)
    return cancel_occurrence!(item) if item.agenda_schedule&.external_uid.present?

    destroy!(item) if item.external_uid.present?
  end

  def destroy!(item)
    assert_account!(item.agenda)
    item.agenda.google_account.api.delete_event(item.agenda.external_id, item.external_uid)
  rescue ::RestClient::NotFound, ::RestClient::Gone
    # Already gone upstream, which is what was asked for.
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] delete failed agenda=#{item.agenda.id} uid=#{item.external_uid} " \
      "#{e.class}: #{e.message}",
    )
    raise Failed, error_message(e, "delete the event")
  end

  # Cancels one occurrence of a Google series. Nothing to do when the series
  # isn't Google's.
  def cancel_occurrence!(item)
    sched = item.agenda_schedule
    return if sched&.external_uid.blank?

    instance_id = item.external_uid.presence || instance_id(item, sched)
    raise Failed, "Couldn't find the matching occurrence on Google Calendar." if instance_id.blank?

    item.agenda.google_account.api.patch_event(
      item.agenda.external_id,
      instance_id,
      { status: "cancelled" },
    )
  rescue ::RestClient::NotFound, ::RestClient::Gone
    # Already absent upstream, which is what was asked for.
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] occurrence-cancel failed agenda=#{item.agenda.id} #{e.class}: #{e.message}",
    )
    raise Failed, "Google rejected the occurrence cancellation: #{e.class}."
  end

  def occurrence_id!(item)
    sched = item.agenda_schedule
    instance_id = (instance_id(item, sched) if sched&.external_uid.present?)
    raise Failed, "Couldn't find the matching occurrence on Google Calendar." if instance_id.blank?

    instance_id
  end

  # Asks Google which instance id belongs to this occurrence. Google's id
  # format varies by event type and source zone, so it isn't built by hand.
  # The window is the occurrence's whole day in the person's zone, and the
  # instance whose `originalStartTime` lands on that date wins, falling back
  # to the only one the window returned. nil on any error; the caller turns
  # that into a failure the person can see.
  def instance_id(item, sched)
    user_tz = ::ActiveSupport::TimeZone[item.user.timezone] || ::Time.zone
    date = item.occurrence_date
    window_start = user_tz.local(date.year, date.month, date.day).beginning_of_day
    window_end   = window_start.end_of_day

    response = item.agenda.google_account.api.list_event_instances(
      item.agenda.external_id,
      sched.external_uid,
      time_min: window_start,
      time_max: window_end,
    )
    return nil unless response.is_a?(::Hash)

    instances = Array(response[:items])
    match = instances.find { |inst|
      stamp = inst.dig(:originalStartTime, :date) || inst.dig(:originalStartTime, :dateTime)
      stamp.present? && Time.zone.parse(stamp.to_s).in_time_zone(item.user.timezone).to_date == date
    }
    (match || instances.first)&.[](:id)
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] instance lookup failed agenda=#{item.agenda.id} #{e.class}: #{e.message}",
    )
    nil
  end

  # PATCHes the series' master event with everything that maps from the
  # schedule: summary, location, description, start and end, and the RRULE.
  # The schedule has to be saved first, because the RRULE is serialized from
  # it.
  def series_update!(sched, schedule_attrs)
    return if sched.external_uid.blank?

    body = {}
    body[:summary]     = schedule_attrs[:name]     if schedule_attrs.key?(:name)
    body[:location]    = schedule_attrs[:location] if schedule_attrs.key?(:location)
    body[:description] = schedule_attrs[:notes]    if schedule_attrs.key?(:notes)
    if schedule_attrs[:start_time].present? && sched.starts_on.present?
      zone = ::ActiveSupport::TimeZone[sched.user.timezone] || Time.zone
      hour, min = schedule_attrs[:start_time].to_s.split(":").map(&:to_i)
      day = sched.starts_on
      start_at = zone.local(day.year, day.month, day.day, hour || 0, min || 0)
      minutes  = schedule_attrs[:duration_minutes] || sched.duration_minutes || 60
      body[:start] = { dateTime: start_at.iso8601 }
      body[:end]   = { dateTime: (start_at + minutes.minutes).iso8601 }
    end
    # A recurrence change that isn't pushed lands locally and is then
    # clobbered by the next sync pull.
    rule_keys = %i[recurrence until_on occurrence_count]
    if rule_keys.any? { |key| schedule_attrs[key].present? }
      rrule_lines = ::GoogleCalendar::RRule.serialize(sched)
      body[:recurrence] = rrule_lines if rrule_lines.present?
    end
    return if body.empty?

    response = sched.agenda.google_account.api.patch_event(
      sched.agenda.external_id,
      sched.external_uid,
      body,
    )
    if response.is_a?(::Hash)
      updated = Time.zone.parse(response[:updated].to_s) if response[:updated].present?
      sched.update!(
        external_etag:       response[:etag] || sched.external_etag,
        external_updated_at: updated || sched.external_updated_at,
      )
    end
    response
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] series PATCH failed agenda=#{sched.agenda.id} #{e.class}: #{e.message}",
    )
    raise Failed, error_message(e, "save the series")
  end

  # Ends the master event's RRULE the day before `cutoff_date`. Rebuilt from
  # the local rule rather than read back from Google: once a person has cut
  # the series, the local schedule is the source of truth.
  def series_truncate!(sched, cutoff_date)
    rrule_lines = ::GoogleCalendar::RRule.serialize(sched, until_on: cutoff_date - 1)
    return if rrule_lines.blank?

    sched.agenda.google_account.api.patch_event(
      sched.agenda.external_id,
      sched.external_uid,
      { recurrence: rrule_lines },
    )
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn(
      "[GoogleCalendar] series truncate failed agenda=#{sched.agenda.id} #{e.class}: #{e.message}",
    )
    raise Failed, error_message(e, "truncate the series")
  end

  # A readable reason from Google's status code, without the stack trace.
  # Most often it is a calendar the account can read but not write.
  def error_message(error, verb)
    code = error.respond_to?(:http_code) ? error.http_code : nil
    case code
    when 403 then "Google refused to #{verb} — you may not have permission on this calendar."
    when 404 then "Google couldn't find the event — it may have been deleted upstream."
    when 410 then "This event is gone from Google. Refresh to see the latest."
    when 429 then "Google rate-limited the request — please try again in a moment."
    else "Couldn't #{verb} on Google (#{error.class.name.demodulize})."
    end
  end
end
