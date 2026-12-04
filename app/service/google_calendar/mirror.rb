# Deleting and cancelling a Google-synced agenda item on Google itself, before
# the change is made here, so a Google rejection leaves both sides as they
# were. Shared by the agenda page and Buddy.
module GoogleCalendar::Mirror
  module_function

  # A Google rejection, with a sentence for the person.
  class Failed < StandardError; end

  # `belongs_to :google_account, optional: true` lets an externally-managed
  # agenda exist with a nil account (hard-deleted account, prod data copied
  # into dev without the matching google_accounts row, etc.).
  def assert_account!(agenda)
    return if agenda.google_account.present?

    raise Failed, "This calendar isn't connected to Google right now. Reconnect it from Manage Agendas to make changes."
  end

  def destroy!(item)
    assert_account!(item.agenda)
    item.agenda.google_account.api.delete_event(item.agenda.external_id, item.external_uid)
  rescue ::RestClient::NotFound, ::RestClient::Gone
    # Already gone upstream — treat as success.
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn("[GoogleCalendar] delete failed agenda=#{item.agenda.id} uid=#{item.external_uid} #{e.class}: #{e.message}")
    raise Failed, error_message(e, "delete the event")
  end

  # One date of a repeating Google event, cancelled on Google.
  def cancel_occurrence!(item)
    sched = item.agenda_schedule
    return if sched&.external_uid.blank?

    instance_id = item.external_uid.presence || find_instance_id(item, sched)
    raise Failed, "Couldn't find the matching occurrence on Google Calendar." if instance_id.blank?

    item.agenda.google_account.api.patch_event(
      item.agenda.external_id,
      instance_id,
      { status: "cancelled" },
    )
  rescue ::RestClient::NotFound, ::RestClient::Gone
    # Already absent upstream — treat as success.
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn("[GoogleCalendar] occurrence-cancel failed agenda=#{item.agenda.id} #{e.class}: #{e.message}")
    raise Failed, "Google rejected the occurrence cancellation: #{e.class}."
  end

  # Whichever of the two the item needs: one date of a repeat, or the whole
  # of a one-off.
  def cancel!(item)
    if item.recurring? || item.phantom?
      cancel_occurrence!(item)
    elsif item.external_uid.present?
      destroy!(item)
    end
  end

  # Ask Google directly which instance id corresponds to the occurrence
  # we're cancelling. We query a narrow window around the occurrence (one
  # full day in the user's tz) and pick the instance whose
  # `originalStartTime` lands on our date. Falls back to nil on any error
  # — caller raises a user-visible failure when that happens.
  def find_instance_id(item, sched)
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
    # Prefer an exact match on originalStartTime; fall back to whatever
    # single instance the window returned.
    match = instances.find { |inst|
      stamp = inst.dig(:originalStartTime, :date) || inst.dig(:originalStartTime, :dateTime)
      stamp.present? && Time.zone.parse(stamp.to_s).in_time_zone(item.user.timezone).to_date == date
    }
    (match || instances.first)&.[](:id)
  rescue ::RestClient::Exception => e
    ::Rails.logger.warn("[GoogleCalendar] instance lookup failed agenda=#{item.agenda.id} #{e.class}: #{e.message}")
    nil
  end

  # Synthesize a user-friendly error from Google's 4xx body when possible,
  # falling back to a class-name hint. Avoids leaking the full stack trace
  # while still pointing at the cause (most often "you don't own this
  # calendar so we can't write it").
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
