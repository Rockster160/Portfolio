# Which application a calendar row is about, written on the row.
#
# An interview exists twice: the beat's own row, which carries
# `job_application.interview_url` on the first line of its notes, and the
# company's own invite, which does not and cannot. `notes` on an invite is the
# event DESCRIPTION - `GoogleCalendar::EventWriter` maps it to `description` and
# pushes it, so anything written there is read by the organizer and every other
# attendee, and the next inbound sync overwrites it anyway.
#
# `metadata` is the opposite on both counts. Nothing writes it outward -
# `ItemMirror` is called by hand from the controllers and the familiar's talents, never
# from a save callback - and `GoogleCalendar::Sync#upsert_one_off` MERGES into
# whatever is already there rather than replacing it. So the pointer lives
# there, and the company's own row can hold the link the internal twin was
# created to hold.
#
# WHY IT IS A STAMP AND NOT A LOOKUP. The chain that needs it runs an hour
# before an interview with nobody watching: `InterviewBrief` reads the
# booking, works out which application it belongs to and starts a research
# session. Reading five signals at that moment is five chances to find nothing,
# and finding nothing there is silent - the invocation fires, returns
# `not_an_interview` in a tenth of a second, and the brief that was never
# written looks exactly like a brief nobody asked for. Resolved when the invite
# lands and stamped on the row, the brief has one integer to read.
#
# Self-healing, so a miss is not permanent: every sync of the event runs this
# again and the stamp short-circuits it once it is there.
module InterviewLink
  module_function

  KEY = "job_application_id".freeze

  # Mail hosts, ATS vendors and the tools in between, whose domain says nothing
  # about who is hiring. Without this list `calendly.com` resolves against the
  # board by name, and the first application belonging to a company called
  # anything like Calendly gets somebody else's interview hung off it.
  #
  # Every one of these has sent a real interview invite: the organizer address
  # on a booking is routinely the scheduler rather than the employer.
  #
  # One string split rather than a word array, so a line can hold the group it
  # belongs to - mailboxes, schedulers, conferencing, then the ATSes and the
  # interview tooling - and so the lookup is a set rather than a scan.
  GENERIC_HOSTS = (
    "gmail.com googlemail.com google.com calendar.google.com icloud.com me.com " \
      "outlook.com hotmail.com live.com yahoo.com proton.me protonmail.com " \
      "calendly.com savvycal.com cal.com hubspot.com chilipiper.com goodtime.io " \
      "zoom.us teams.microsoft.com webex.com whereby.com meet.google.com " \
      "greenhouse.io myworkday.com workday.com lever.co hire.lever.co " \
      "ashbyhq.com smartrecruiters.com icims.com jobvite.com breezy.hr " \
      "teamtailor.com brighthire.ai metaview.ai"
  ).split.to_set.freeze

  # Returns the JobApplication this booking belongs to, or nil.
  #
  # Stamps the row on the way through, so the expensive half runs once. A nil is
  # not stamped: an event that resolves to nothing today is an event whose
  # application may be opened tomorrow, and a "no" cached forever is the bug
  # this module exists to fix wearing different clothes.
  def application_for(item, user)
    return nil if item.nil? || user.nil?

    found = stamped(item, user)
    return found if found

    found = resolve(item, user)
    stamp!(item, found) if found
    found
  end

  # The hook: called wherever a booking is written from the outside, which is
  # `Emails::InviteSync` for an invite that arrived as mail and
  # `GoogleCalendar::Sync` for one that came down a calendar. Both run again
  # every time the organizer touches the event, which is what makes a missed
  # resolution temporary rather than permanent.
  # Never raises. It runs inside mail ingest and inside a calendar sync page,
  # and neither of those may fail because a pointer could not be worked out: a
  # booking that is on the day without knowing which job it belongs to is worth
  # far more than no booking at all. The next sync of the event tries again.
  def link!(item, user: nil)
    application_for(item, user || item&.agenda&.user)
  rescue StandardError => e
    ::Rails.logger.warn("[InterviewLink] item #{item&.id}: #{e.class}: #{e.message}")
    nil
  end

  # Read in order, strongest first, and the first one that answers wins.
  #
  # NOTHING HERE GUESSES FROM A NAME ALONE. A fuzzy match against the board is
  # how an event called "Lunch with Dave" acquires an application, so every step
  # needs the row to be named by something the booking itself carries: a link
  # somebody wrote, a mail already triaged against the board, an address, or the
  # company's name in the title.
  def resolve(item, user)
    from_notes_link(item, user) ||
      from_invite_email(item, user) ||
      from_addresses(item, user) ||
      from_title(item, user)
  end

  # ---- the signals, strongest first ---------------------------------------

  def stamped(item, user)
    id = metadata_of(item)[KEY]
    return nil if id.blank?

    user.job_applications.find_by(id: id)
  end

  # The internal twin's own line, and the path that already worked. `JobNote`
  # puts `interview_url` first on every row a beat writes, so this is the one
  # signal that is there on purpose rather than inferred.
  def from_notes_link(item, user)
    id = item.notes.to_s[%r{/interviews/(\d+)}, 1]
    return nil if id.blank?

    user.job_applications.find_by(id: id)
  end

  # The mail the invite arrived in, which `Emails::InviteSync` records as
  # `metadata.invite.email_id`. A mail that went through job triage carries the
  # note it was filed as, and that note already belongs to an application -
  # which makes this the only signal that needs no matching at all.
  #
  # The invite mail itself often has an empty `job_triage`: a calendar invite is
  # handled by the invite path and never classified as job mail. So the triaged
  # mail from the SAME SENDER is read too - Patrick's "Next Steps" mail is
  # triaged against Clio, and his invite three days later is not.
  def from_invite_email(item, user)
    email = invite_email(item, user)
    return nil if email.nil?

    from_triage(email, user) || from_sender_history(email, user, item)
  end

  def invite_email(item, user)
    id = metadata_of(item).dig("invite", "email_id")
    return nil if id.blank?

    user.emails.find_by(id: id)
  end

  def from_triage(email, user)
    triage = email.job_triage.to_h
    note = user.job_notes.find_by(id: triage["job_note_id"]) if triage["job_note_id"].present?
    return note.job_application if note

    return nil if triage["company"].blank?

    ::Familiar::JobHunt.resolve_application(user, triage["company"], said: triage["headline"])
  end

  # Somebody who has written to him before about a job, writing again. Keyed on
  # the address rather than the thread, because a recruiter's invite is a fresh
  # thread from a calendar server and shares no headers with the mail that set
  # it up.
  def from_sender_history(email, user, item)
    addresses(item).each { |address|
      scope = user.emails.from_search(address)
      scope = scope.where("emails.job_triage ->> 'company' IS NOT NULL")
      hit = scope.where.not(id: email.id).order(id: :desc).first
      next if hit.nil?

      found = from_triage(hit, user)
      return found if found
    }
    nil
  end

  # The organizer and everybody else on the invite. His own addresses are not
  # candidates, and neither is a scheduler's - see GENERIC_HOSTS.
  #
  # `known_sender?` is read first and across the whole board, because an entry
  # in `known_as` is something he typed after the ordinary matching got this
  # exact thing wrong once. A correction outranks a derivation.
  def from_addresses(item, user)
    board = user.job_applications.to_a
    candidates = addresses(item)

    # Both passes run over ALL the addresses before the next one starts, which
    # is the precedence and not an accident of ordering: a correction on the
    # third attendee still beats a name derived from the organizer's domain.
    named = candidates.lazy.filter_map { |address|
      board.find { |job| job.known_sender?(address) }
    }.first
    return named if named

    candidates.lazy.filter_map { |address| derived_from(address, item, user) }.first
  end

  def derived_from(address, item, user)
    name = employer_name(address)
    return nil if name.blank?

    ::Familiar::JobHunt.resolve_application(user, name, said: said_for(item))
  end

  # The company's name in the event's own title: "Rocco Nicholls - Clio
  # Screening Interview".
  #
  # Containment, and in the strict direction - the board's name has to appear in
  # the title, never the other way round. `resolve_application` is fuzzy, and
  # fuzzy against a sentence is how "Call with September" finds a company.
  def from_title(item, user)
    title = item.name.to_s
    return nil if title.blank?

    flat = normalize(title)
    hits = user.job_applications.live.to_a.select { |job|
      name = normalize(job.company)
      name.present? && name.length >= 3 && flat.include?(name)
    }
    return nil if hits.empty?
    return hits.first if hits.one?

    ::Familiar::JobHunt.resolve_application(user, hits.first.company, said: said_for(item))
  end

  # ---- one row for one interview -------------------------------------------

  # The company's own row for an interview at this minute, if there is one.
  #
  # `JobNote` asks this before writing a row of its own: the invite can hold
  # the pointer now, which is the only thing the internal twin ever existed to
  # carry, so a second row beside it says nothing the first one doesn't.
  def official_twin(application, at)
    user = application&.user
    return nil if user.nil? || at.blank? || application.company.blank?

    scope = user.accessible_agenda_items.event.not_cancelled.where(start_at: at)
    like = "%#{::AgendaItem.sanitize_sql_like(application.company)}%"
    scope.where("agenda_items.name ILIKE ?", like).to_a.find { |row| official?(row) }
  end

  # A row somebody else sent: it came down a calendar, or it arrived as an
  # invite in the mail. Either way its notes are the organizer's description
  # and are not ours to write - only `metadata` is.
  def official?(item)
    item.external_uid.present? || item.invite_details["uid"].present?
  end

  # ---- which row acts ------------------------------------------------------

  # ONE INTERVIEW IS TWO ROWS, and now both of them resolve.
  #
  # That is the point of this module and it is also its one cost: the
  # attunement matches both rows, so both invocations reach whatever is on the other
  # end. Before, only the beat's own row carried the link, so the invite's
  # invocation stopped at `not_an_interview` and he heard once by accident.
  #
  # The beat's row is the one that knows - it carries the link, the brief and
  # the address InterviewVenue filled in, while the invite carries whatever
  # conferencing Google attached to it. So ours acts, the invite stands down,
  # and an invite with no row of ours at its minute acts for itself, which is
  # the case that used to produce nothing at all.
  def owner?(item, application, user)
    return true if internal?(item)

    twins(item, application, user).none? { |row| internal?(row) }
  end

  # A row a job beat wrote, which is the only kind that can carry the link.
  def internal?(item) = item.notes.to_s.match?(%r{/interviews/\d+})

  # The other rows for this same interview: an event at the same minute with
  # the company in its title. The minute and not the day, because two rounds
  # with one company in an afternoon are two interviews.
  def twins(item, application, user)
    return [] if item.start_at.blank? || application&.company.blank?

    scope = user.accessible_agenda_items.event.not_cancelled.where(start_at: item.start_at)
    scope = scope.where.not(id: item.id)
    like = "%#{::AgendaItem.sanitize_sql_like(application.company)}%"
    scope.where("agenda_items.name ILIKE ?", like).to_a
  end

  # ---- writing it down -----------------------------------------------------

  # `update_column`, for three reasons that all point the same way: this is a
  # derived pointer rather than something he did, so it is not an edit to
  # record, not an edit to undo, and not a reason to fire the agenda's
  # invocations. It also leaves `locally_modified_at` alone, which is what stops a
  # stamp from being read as a local edit that should win over Google's next
  # version of the event.
  # rubocop:disable Rails/SkipsModelValidations -- skipping them is the point
  def stamp!(item, application)
    return if item.nil? || application.nil?
    return if metadata_of(item)[KEY].to_i == application.id

    item.update_column(:metadata, metadata_of(item).merge(KEY => application.id))
  end
  # rubocop:enable Rails/SkipsModelValidations

  # ---- the small shared bits ----------------------------------------------

  def metadata_of(item) = (item.metadata.is_a?(Hash) ? item.metadata : {})

  def addresses(item)
    mine = own_addresses(item)
    people = [metadata_of(item)["organizer"], *Array(metadata_of(item)["attendees"])]
    people.filter_map { |person|
      next unless person.is_a?(Hash)

      address = person["email"].to_s.strip.downcase
      next if address.blank? || mine.include?(address)

      address
    }.uniq
  end

  # His own addresses, which are never a candidate for who is hiring. The
  # invite records which of them it was sent to, and an attendee flagged `self`
  # is him however it is spelled.
  def own_addresses(item)
    invite = metadata_of(item)["invite"]
    said = invite.is_a?(Hash) ? [invite["replying_as"], invite["sending_from"]] : []
    mine = Array(metadata_of(item)["attendees"]).filter_map { |person|
      person["email"] if person.is_a?(Hash) && person["self"]
    }
    (said + mine).compact.to_set { |address| address.to_s.strip.downcase }
  end

  # The employer's name as far as an address can give it: the label in front of
  # the public suffix, so `pat.macallister@clio.com` is `clio` and
  # `careers@jobs.acme.co.uk` is `acme`. Nil for anything on GENERIC_HOSTS.
  def employer_name(address)
    domain = address.to_s.split("@", 2).last.to_s.downcase
    return nil if domain.blank? || GENERIC_HOSTS.include?(domain)

    labels = domain.split(".")
    return nil if labels.length < 2

    # A two-letter second-to-last label is a country-code second level
    # (`co.uk`, `com.au`), so the name is one further in.
    name = (labels[-2].to_s.length <= 2 && labels.length >= 3 ? labels[-3] : labels[-2])
    name.to_s.length >= 3 ? name : nil
  end

  # What `resolve_application` reads to tell two roles at one company apart. The
  # title first, because a booking says which round it is, and the notes behind
  # it because the organizer's description often names the role in full.
  def said_for(item)
    [item.name, item.notes.to_s.first(400)].compact.join(" ")
  end

  def normalize(text) = text.to_s.downcase.gsub(/[^a-z0-9 ]/, " ").squeeze(" ").strip
end
