# frozen_string_literal: true

# The event inside a mail's calendar part: the invite a recruiter's calendar
# sends alongside the words, as a `text/calendar` part or as a file called
# something.ics.
#
# It is often the only place the time is written. A Calendly booking sent
# through Outlook carries a body of links and a LinkedIn URL, and the slot
# itself only in here - so anything reading the text alone sees an interview
# being arranged and never learns when it is.
class Emails::CalendarInvite
  # Outlook names zones the Windows way, which neither Rails nor tzinfo reads.
  # Anything not listed is tried as an IANA name, which is what everything else
  # sends.
  WINDOWS_ZONES = {
    "Eastern Standard Time"     => "America/New_York",
    "Central Standard Time"     => "America/Chicago",
    "Mountain Standard Time"    => "America/Denver",
    "US Mountain Standard Time" => "America/Phoenix",
    "Pacific Standard Time"     => "America/Los_Angeles",
    "Alaskan Standard Time"     => "America/Anchorage",
    "Hawaiian Standard Time"    => "Pacific/Honolulu",
    "GMT Standard Time"         => "Europe/London",
    "UTC"                       => "UTC",
  }.freeze

  STAMP = "%Y%m%dT%H%M%S"

  # The length of one that gives neither an end nor a duration, the same as an
  # event added here without one.
  DEFAULT_LENGTH = 30.minutes

  # iCalendar's PARTSTAT said in Google's words, because that is the vocabulary
  # the agenda, its RSVP buttons and every attendee row already speak. Anything
  # else - DELEGATED, IN-PROCESS - reads as not yet answered, which is what it
  # means to anybody looking at who is coming.
  PARTICIPATION = {
    "ACCEPTED"     => "accepted",
    "DECLINED"     => "declined",
    "TENTATIVE"    => "tentative",
    "NEEDS-ACTION" => "needsAction",
  }.freeze

  # The properties that can appear more than once in one event and have to be
  # kept all of, where every other property is read as the first of its name.
  REPEATED = %w[ATTENDEE].freeze

  # Properties that exist only on a meeting somebody joins, carrying the link
  # to join it. They beat LOCATION, because a meeting with one of these has no
  # room: Outlook writes "Microsoft Teams Meeting" there, which is the name of
  # a program rather than somewhere to be.
  JOINABLE = %w[X-MICROSOFT-SKYPETEAMSMEETINGURL X-GOOGLE-CONFERENCE].freeze

  # The repeat rule, kept as the lines RFC 5545 writes it in rather than read
  # here. `GoogleCalendar::RRule` already translates exactly these strings -
  # Google's API hands them over verbatim - so a standup that arrives as mail
  # and one that arrives through the calendar are understood by one reader.
  REPEATS = /\A(?:RRULE|EXDATE|RDATE)[;:]/

  # A part is the calendar part either by saying so or by being a file with the
  # extension. Both happen and neither is the sender being unusual: Google and
  # Exchange send `text/calendar` inline, while a forwarded invite arrives as an
  # `application/ics` - or a bare `application/octet-stream` - attachment, and
  # for months those were mail with no time in it at all.
  def self.from_parts(parts)
    part = Array(parts).find { |each| calendar_part?(each) }
    part && parse(part.decoded)
  rescue StandardError => e
    Rails.logger.warn("[Emails::CalendarInvite] #{e.class}: #{e.message}")
    nil
  end

  def self.calendar_part?(part)
    return true if part.mime_type == "text/calendar"

    part.filename.to_s.downcase.end_with?(".ics")
  end

  # Nil unless the event has a time that can be placed. A start written with
  # no zone at all ("floating") or as a bare date is not an appointment
  # anybody could be on time for, and guessing a zone for it would book the
  # interview at the wrong hour.
  def self.parse(text)
    lines = unfold(text.to_s)
    method = lines.find { |line| line.start_with?("METHOD:") }.to_s.delete_prefix("METHOD:")
    fields = event_fields(lines)
    starts_at = time_of(fields["DTSTART"])
    return nil if starts_at.nil?

    {
      starts_at:   starts_at,
      ends_at:     time_of(fields["DTEND"]) || (starts_at + length_of(fields["DURATION"])),
      summary:     text_of(fields["SUMMARY"]),
      location:    place_of(fields),
      description: text_of(fields["DESCRIPTION"]),
      uid:         text_of(fields["UID"]),
      sequence:    text_of(fields["SEQUENCE"]).to_i,
      method:      method.upcase.presence,
      recurrence:  repeats_of(lines),
      occurrence:  time_of(fields["RECURRENCE-ID"]),
      organizer:   person(fields["ORGANIZER"]),
      attendees:   Array(fields["ATTENDEE"]).filter_map { |field| person(field) },
      cancelled:   method.casecmp?("CANCEL") || text_of(fields["STATUS"]).to_s.casecmp?("CANCELLED"),
    }
  end

  # INSIDE THE EVENT ONLY. Every VTIMEZONE above it carries RRULEs of its own,
  # saying when a daylight-saving rule began - and a standup that inherited one
  # of those would repeat on the first Sunday in November, forever.
  def self.repeats_of(lines)
    inside = lines.drop_while { |line| line != "BEGIN:VEVENT" }.drop(1)
    inside.take_while { |line| line != "END:VEVENT" }.grep(REPEATS).presence
  end

  # WHERE TO BE, which for everything but an Exchange invite is the LOCATION.
  # Exchange leaves it empty on every Teams meeting it sends and writes the
  # join link into the words instead, so the slot arrived with nowhere on it -
  # and the agenda, the heads-up two minutes before and the beat filed against
  # the application all read the location.
  #
  # Resolved here rather than in each of those, the same way the Google sync
  # folds a Meet link into the location it stores - see
  # GoogleCalendar::Sync#event_location. A link in the DESCRIPTION only counts
  # when there is no location at all: an organizer's words are full of URLs,
  # and a stated room is not overruled by one of them.
  def self.place_of(fields)
    link = JOINABLE.filter_map { |name| text_of(fields[name]) }.first
    return link if link

    stated = text_of(fields["LOCATION"])
    return stated if stated

    ::MeetingLink.in(text_of(fields["DESCRIPTION"]))
  end

  # A long line continues on the next one after a leading space or tab.
  def self.unfold(text)
    text.gsub(/\r\n?/, "\n").gsub(/\n[ \t]/, "").split("\n")
  end

  # The first of each property inside the VEVENT, as [params, value] - except
  # the repeating ones, which come back as a list of those pairs. The time zone
  # blocks above it carry DTSTARTs of their own, for when a rule began.
  def self.event_fields(lines)
    inside = lines.drop_while { |line| line != "BEGIN:VEVENT" }.drop(1)
    inside.take_while { |line| line != "END:VEVENT" }.each_with_object({}) { |line, fields|
      head, value = line.split(":", 2)
      next if value.nil?

      name, *params = head.split(";")
      name = name.upcase
      if REPEATED.include?(name)
        (fields[name] ||= []) << [params, value]
      else
        fields[name] ||= [params, value]
      end
    }
  end

  def self.time_of(field)
    return nil if field.nil?

    params, value = field
    return ::Time.strptime("#{value.delete_suffix("Z")} UTC", "#{STAMP} %Z").utc if value.end_with?("Z")

    tzid = params.filter_map { |param| param.split("=", 2).last.delete('"') if param.start_with?("TZID=") }.first
    zone = tzid && ::ActiveSupport::TimeZone[WINDOWS_ZONES[tzid] || tzid]
    return nil if zone.nil? || !value.match?(/\A\d{8}T\d{6}\z/)

    zone.strptime(value, STAMP)
  end

  def self.length_of(field)
    length = ::ActiveSupport::Duration.parse(field.last.strip) if field
    length&.positive? ? length : DEFAULT_LENGTH
  rescue ::ActiveSupport::Duration::ISO8601Parser::ParsingError
    DEFAULT_LENGTH
  end

  def self.text_of(field)
    return nil if field.nil?

    field.last.gsub(/\\([,;\\])/, '\1').gsub(/\\n/i, " ").strip.presence
  end

  # One ORGANIZER or ATTENDEE as an attendee hash, in the shape the agenda
  # stores Google's: string keys, because that is what reading the column back
  # gives and a row built here has to compare equal to one that was synced.
  #
  # Nil without an address. A `mailto:` with nothing after it is what Exchange
  # writes for a room or a resource, and a guest with no way to reach them is
  # not somebody to show in the list.
  def self.person(field)
    return nil if field.nil?

    params, value = field
    address = value.to_s.sub(/\Amailto:/i, "").strip.downcase.presence
    return nil if address.nil?

    {
      "email"           => address,
      "display_name"    => param_of(params, "CN"),
      "response_status" => PARTICIPATION.fetch(param_of(params, "PARTSTAT").to_s.upcase, "needsAction"),
      "optional"        => param_of(params, "ROLE").to_s.casecmp?("OPT-PARTICIPANT"),
    }.compact
  end

  def self.param_of(params, name)
    found = Array(params).find { |param| param.upcase.start_with?("#{name}=") }
    found&.split("=", 2)&.last.to_s.delete('"').strip.presence
  end
end
