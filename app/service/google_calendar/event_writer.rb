# Mirrors a user edit on a Google-synced AgendaItem back to Google
# Calendar via the events.patch / events.delete / events.insert endpoints,
# so the two views stay in sync without us depending on the next pull.
#
# Convention:
#   * Color is the ONLY field treated as a local-only override. It writes
#     to `local_color` and never propagates to Google.
#   * Every other user-visible field (name, start/end, location, notes,
#     all_day) translates to Google's payload shape and PATCHes the event.
#   * Errors bubble up; the controller is responsible for showing a
#     useful error and NOT persisting the local change on failure.
module GoogleCalendar::EventWriter
  module_function

  # Returns the mapped local_attrs + the Google-side patch body.
  # Caller is responsible for: applying local_attrs to the row only AFTER
  # the patch succeeds, and surfacing any RestClient exception.
  #
  #   local_attrs, patch_body = GoogleCalendar::EventWriter.translate(item_params)
  #
  # If the only field changed is `color`, patch_body is empty and the
  # caller can skip the Google call entirely.
  #
  # An all-day event has a `date` and a timed one a `dateTime`. Google refuses an
  # event with both, so each is sent with the other cleared. `zone` is the one an
  # all-day event's dates are read in.
  def translate(item_params, zone: ::Time.zone)
    attrs = item_params.to_h.with_indifferent_access
    local_attrs = {}
    google_attrs = {}

    if attrs.key?(:color)
      # Color → local-only override. Sync writes Google's color into
      # `color`; UI sets `local_color` so the override survives.
      local_attrs[:local_color] = attrs[:color].presence
    end

    google_attrs[:summary]     = attrs[:name]        if attrs.key?(:name)
    google_attrs[:location]    = attrs[:location]    if attrs.key?(:location)
    google_attrs[:description] = attrs[:notes]       if attrs.key?(:notes)

    if [true, "true", "1"].include?(attrs[:all_day])
      google_attrs[:start] = all_day_time(attrs[:start_at], zone) if attrs[:start_at].present?
      google_attrs[:end]   = all_day_time(attrs[:end_at], zone)   if attrs[:end_at].present?
    else
      google_attrs[:start] = timed(attrs[:start_at]) if attrs[:start_at].present?
      google_attrs[:end]   = timed(attrs[:end_at])   if attrs[:end_at].present?
    end

    [local_attrs, google_attrs]
  end

  # A series' master event, its first date. Google won't expand a repeating timed
  # event that doesn't name its zone.
  def series_times(sched)
    zone = ::ActiveSupport::TimeZone[sched.user.timezone] || ::Time.zone
    first = sched.starts_on
    if sched.all_day?
      days = [(sched.duration_minutes.to_i / 1440.0).round, 1].max
      return {
        start: { date: first.to_s, dateTime: nil, timeZone: nil },
        end:   { date: (first + days).to_s, dateTime: nil, timeZone: nil },
      }
    end

    starts = sched.occurrence_start_at(first)
    ends = starts + (sched.duration_minutes || 60).minutes
    named = { timeZone: zone.tzinfo.name }
    { start: timed(starts).merge(named), end: timed(ends).merge(named) }
  end

  # What one changed date of a series needs to be as the series has it again.
  def series_date(item)
    sched = item.agenda_schedule
    date = item.series_date
    body = {}
    body[:summary] = sched.name if item.name != sched.name
    body[:location] = sched.location.to_s if item.location.presence != sched.location.presence
    body[:description] = sched.notes.to_s if item.notes.presence != sched.notes.presence
    body[:status] = :confirmed if item.tentative?
    people = Array(sched.metadata.to_h["attendees"])
    if people.any? && item.attendees != people
      body[:attendees] = people.map { |person| attendee(person) }
    end
    times = { start_at: sched.occurrence_start_at(date), end_at: sched.occurrence_end_at(date) }
    body.merge(translate(times.merge(all_day: sched.all_day?), zone: item.user.timezone).last)
  end

  def attendee(person)
    {
      email:          person["email"],
      displayName:    person["display_name"],
      responseStatus: person["response_status"],
      optional:       person["optional"],
    }.compact
  end

  # The same body for a new event, which has nothing to clear.
  def without_blanks(body)
    body.transform_values { |value| value.is_a?(::Hash) ? value.compact : value }
  end

  def all_day_time(value, zone)
    { date: parse_date(value, zone).to_s, dateTime: nil, timeZone: nil }
  end

  def timed(value)
    { dateTime: parse_time(value).iso8601, date: nil }
  end

  def parse_date(value, zone=::Time.zone)
    return value.to_date if value.is_a?(::Date) && !value.is_a?(::DateTime)
    return ::Date.parse(value) if value.is_a?(::String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    parse_time(value).in_time_zone(zone).to_date
  end

  def parse_time(value)
    value.is_a?(::Time) || value.is_a?(::DateTime) ? value : ::Time.zone.parse(value.to_s)
  end
end
