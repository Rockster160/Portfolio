# The nudge two minutes before an interview: the link to join, or a heads-up
# that it is a call and the phone is about to ring.
#
# Hung off the same event as the brief, by the same Jil task, one trigger
# further along:
#
#   Interview event on the agenda
#     -> Jil "Interview Prep Schedule"  (-60 brief, -2 heads-up)
#       -> ScheduledTrigger "interview-join"
#         -> Jil "Interview Join"       (Interview.headsUp(itemId))
#           -> HERE: one message, with a push
#
# The link is rarely on our own row. Ours is written by a job beat and carries
# whatever the email said; the company's synced invite is where Google and
# Teams put the join link. So the twin - same minute, company in the title -
# is read as well, ours first.
module ByteInterviewPrep
  module HeadsUp
    module_function

    TRIGGER = "interview-join".freeze
    SOURCE = "interview_join".freeze

    # A street number then a word - "2600 W Executive Pkwy". A phone number in
    # the location field starts with a digit too, but never a digit and a space.
    ADDRESS_RE = /\A\s*\d+\s+[[:alpha:]]/

    PHONE_RE = /phone (?:call|screen|interview)|(?:will|'ll) call you|call you at|I will call/i

    # What the -2 minute trigger reaches. Production only for the reason
    # `ByteInterviewPrep.dispatch` gives: a dev box arms its own copy of every
    # trigger, and his phone would buzz twice.
    def dispatch(user, item_id)
      return :not_production unless ::Rails.env.production?

      item = ::AgendaItem.locate_for_user(item_id, user)
      return :no_event if item.nil?

      # The listener matches both rows of an interview, and BOTH of them now
      # name the application - `InterviewLink` stamps the company's invite as
      # well as ours, which is the whole point of it. So hearing once is no
      # longer a side effect of only one row resolving; `already_sent?` is what
      # enforces it, keyed on the interview rather than on the row.
      #
      # An invite with no row of ours at its minute is another session of an
      # interview booked that day, and answers for itself.
      application = ByteInterviewPrep.application_for(item, user) || other_session_of(item, user)
      return :not_an_interview if application.nil?
      # The twin sends instead. See InterviewLink.owner?.
      return :twin_sends unless ::InterviewLink.owner?(item, application, user)

      send!(user, application: application, item: item)
    rescue StandardError => e
      ::Rails.logger.warn("[InterviewHeadsUp] failed: #{e.class}: #{e.message}")
      ::Buddy::Errors.report(section: "interview_heads_up", exception: e, user: user) if defined?(::Buddy::Errors)
      :failed
    end

    def send!(user, application:, item:)
      target = ::ByteConversation.for_self_initiated(user)
      return :no_thread if target.nil?
      return :already_sent if already_sent?(target, item, application, user)

      how = how(item, application, user)
      # In the building already, or on the way. A buzz with no link in it two
      # minutes before is just a buzz.
      return :in_person if how[:kind] == :in_person

      ::Buddy::CompanionDelivery.deliver_plain(
        user:         user,
        conversation: target,
        text:         said(application, how),
        metadata:     {
          "kind"           => "buddy",
          "source"         => SOURCE,
          "agenda_item_id" => item.id,
          "joins_by"       => how[:kind].to_s,
        },
        push_title:   "#{application.company} in 2 minutes",
      )
      how[:kind]
    end

    # A re-armed trigger can fire twice, and both rows of one interview carry
    # one; neither should be a second buzz.
    # ONE INTERVIEW, ONE BUZZ, however many rows it has.
    #
    # Keyed on the row until both rows of an interview resolved to the same
    # application, which is what `InterviewLink` changed: the company's invite
    # and ours each fired their own trigger, each found the row's own id
    # unsent, and he got the same heads-up twice two minutes before the call.
    # `twins` is the same set `how` already reads for a join link - an event at
    # the same minute with the company in its title.
    def already_sent?(target, item, application, user)
      ids = [item.id, *twins(item, application, user).map(&:id)].map(&:to_s)
      scope = target.byte_messages.where("byte_messages.metadata ->> 'source' = ?", SOURCE)
      scope.exists?(["byte_messages.metadata ->> 'agenda_item_id' = ANY (ARRAY[?])", ids])
    end

    # `{ kind: :link, url: }`, `{ kind: :in_person }`, or `{ kind: :phone, said: }`.
    #
    # An address on OUR row wins over a link on the invite: Google attaches a
    # Meet to every event it creates, so an onsite with a Meet link on the
    # invite is still an onsite.
    def how(item, application, user)
      return { kind: :in_person } if item.location.to_s.match?(ADDRESS_RE)

      rows = [item, *twins(item, application, user)]
      texts = rows.flat_map { |row| [row.location, row.notes] }
      url = texts.lazy.filter_map { |text| ::MeetingLink.in(text) }.first
      url ||= invite_note_url(item, application, user)
      return { kind: :link, url: url } if url

      { kind: :phone, said: rows.any? { |row| row.notes.to_s.match?(PHONE_RE) } }
    end

    # The company's synced invite: the same minute, on a calendar he can see,
    # with the company somewhere in the title.
    def twins(item, application, user)
      ::InterviewLink.twins(item, application, user)
    end

    # The application behind an invite that is the second half of a split
    # interview: a row of ours the same day, its company in this
    # invite's title. Nil while a row of ours shares this minute, because that
    # row sends its own heads-up and reads this invite as its twin.
    def other_session_of(item, user)
      day = item.start_at.in_time_zone(user.timezone).all_day
      scope = user.accessible_agenda_items.event.not_cancelled.where(start_at: day)
      scope = scope.where.not(id: item.id)
      # The stamp as well as the link: a row of ours carries the link in its
      # notes, and a row the company sent carries the pointer on `metadata`.
      # Reading only the notes would miss a split interview whose first session
      # was booked by the company rather than twinned.
      rows = scope.where(
        "agenda_items.notes LIKE ? OR agenda_items.metadata ->> 'job_application_id' IS NOT NULL",
        "%/interviews/%",
      ).order(:start_at).to_a
      return nil if rows.any? { |row| row.start_at == item.start_at }

      title = item.name.to_s.downcase
      rows.filter_map { |row| ByteInterviewPrep.application_for(row, user) }.find { |application|
        application.company.present? && title.include?(application.company.downcase)
      }
    end

    # An invite from a sender Google doesn't know never reaches the synced
    # calendar, so there is no twin - but the invite mail still lands on the
    # application as a note. Only a note naming THIS interview's date, newest
    # first: an earlier round's invite carries a link that no longer works.
    def invite_note_url(item, application, user)
      day   = item.start_at.in_time_zone(user.timezone)
      dates = [day.strftime("%b %-d, %Y"), day.strftime("%B %-d, %Y"), day.to_date.iso8601]
      notes = application.notes.recent.to_a.select { |note| dates.any? { |date| note.body.to_s.include?(date) } }
      notes.lazy.filter_map { |note| ::MeetingLink.in(note.body) }.first
    end

    def said(application, how)
      case how[:kind]
      when :link
        "#{application.company} starts in 2 minutes - here's the link.\n\n#{how[:url]}"
      when :phone
        if how[:said]
          "#{application.company} starts in 2 minutes - it's a phone call, keep your phone close."
        else
          "#{application.company} starts in 2 minutes. There's no link on the booking, " \
            "so it's probably a call - keep an eye on your phone."
        end
      end
    end
  end
end
