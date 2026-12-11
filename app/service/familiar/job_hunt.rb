module Familiar
  # The job search, as the familiar sees it: the board, and the mail that has come in
  # about them.
  #
  # Two halves that only make sense together. The applications are what a note
  # can be attached to, and the mail is what there is to say. Handing over one
  # without the other produces the two failures this is shaped to avoid - a
  # company named with nothing known to have happened, or a beat with nowhere
  # to put it.
  #
  # On demand via get_context, never prompt-resident. Most days nothing has
  # moved, and seventeen applications in every prompt is a page of context to
  # answer a question nobody asked.
  module JobHunt
    module_function

    # Enough to cover "did I hear back from anyone this week?" without turning
    # into the whole archive. The board itself is short by nature.
    MAIL_WINDOW = 30.days
    MAX_MAIL = 15

    # Legal suffixes, stripped only when they TRAIL the name. JobSearch requires
    # every token to land somewhere, which is right for a person typing into the
    # board's search box and wrong for a name lifted off an ATS footer: "CSC
    # Generation, Inc." arrives as three tokens, "inc." matches nothing, and the
    # whole query scores nil against the application it obviously means.
    #
    # Trailing only, because these words are ordinary inside a name - "Co-op
    # Group", "Limited Run Games" - and a blanket strip would eat half of one.
    LEGAL_SUFFIXES = %w[
      inc
      incorporated
      llc
      lp
      llp
      ltd
      limited
      corp
      corporation
      co
      plc
      gmbh
      ag
      sa
      nv
      bv
      pty
      holdings
    ].freeze

    # One place, because both callers get it wrong in the same way otherwise:
    # Emails::JobTriage matching a verdict's company to decide whether to offer,
    # and add_job_note resolving what the model named.
    #
    # EVERY application, settled ones included. It was live-only, on the
    # reasoning that a beat on a job closed months ago is nearly always a
    # misfire - and the cost of that is a conversation about an already-closed
    # application, which is off the board the model can see and unresolvable.
    # With no way to be right and no way to say so, the model reaches for the
    # nearest live company and settled the wrong one.
    #
    # A closed application is still a thing that happened to them and still a
    # thing they talk about. Being unable to see it doesn't stop the sentence
    # arriving - it just removes the correct answer.
    # EVERY row on the board for this company. One company can hold several
    # applications - three Aledade roles in one day - and a resolver that
    # answered with the first of them was the whole of why two of those jobs
    # ended up on one timeline.
    #
    # `by_company` rather than the full search: this is a RESOLUTION, and the
    # only field that can answer it is the company's own name. An OpenAI
    # confirmation landed on an OnBoard row because a jobhunt note on that row
    # mentioned openai and nothing else on the board did, so `rows.one?` called
    # it settled. The classifier had been right; the matcher was reading note
    # bodies. Role, tag, link and status weights stay where they were written
    # for, which is the search box on the board itself.
    def applications_for(user, company)
      name = company.to_s.strip
      return [] if name.empty?

      board = JobApplication.where(user: user)
      # A name he has already written down as this employer's settles it on its
      # own. Nothing below gets a say: the other names exist precisely because
      # the matching below read this one wrong once.
      answering = by_other_name(board, name)
      return answering if answering.any?

      hits  = JobSearch.by_company(board, normalize(name)).to_a
      # `by_company` is FUZZY - it keeps every row that scores at all - so a
      # near-miss comes back beside the exact match rather than behind it.
      # "github" and "gitlab" are two edits apart, which is inside the
      # allowance for a six-letter name, so a GitHub mail came back with the
      # GitHub row at 100 and a GitLab row at 40 and the seed said the company
      # was on the board twice. The seed lists rows without their company names,
      # so nothing downstream could see the second one was a different company.
      #
      # An exact name settles it. Otherwise the same rule the head-word fallback
      # below already carries: several rows for ONE company is the thing this
      # exists to return, and several companies is a coin toss.
      exact = hits.select { |job| normalize(job.company) == normalize(name) }
      return exact if exact.any?
      return hits if hits.any? && hits.map { |job| normalize(job.company) }.uniq.one?
      return [] if hits.any?

      # Still nothing: try the leading word on its own, for the "Netflix Talent
      # Acquisition" shape where the extra words are a department rather than
      # part of the name.
      head = normalize(name).split.first
      return [] if head.blank?

      matches = JobSearch.by_company(board, head).to_a
      # One head word matching two DIFFERENT companies is still a coin toss, and
      # a note on the wrong company is worse than no note. Two rows for the SAME
      # company is not a coin toss - it is the thing this exists to return.
      matches.map(&:company).uniq.one? ? matches : []
    end

    # The ONE row a beat belongs to, or nil when that can't be said.
    #
    # `said` is whatever text is going with the beat - the role, the headline,
    # the note. It only comes into it when the company holds more than one
    # application, and then it is the only thing that can tell them apart.
    # Nil rather than a guess when it can't: callers turn that into a question
    # naming the roles, which is answerable, where a note on the wrong one is
    # silent and permanent.
    def resolve_application(user, company, said: nil)
      rows = applications_for(user, company)
      return nil if rows.empty?
      return rows.first if rows.one?

      narrowed = rows.select { |job| role_named_in?(job, said) }
      # Still several: take the ones the text names IN FULL. SAME_ROLE is half
      # the role's words, which two rows at the same company clear on seniority
      # and discipline alone - "Lead Principal Platform Software Engineer" and
      # "Sr Lead Software Engineer - Agentic AI" share lead/software/engineer,
      # so a headline naming the first of them scores both and resolves
      # neither. A row the text names whole beats one it names in part.
      narrowed = narrowed.select { |job| role_named_in?(job, said, ratio: WHOLE_ROLE) } if narrowed.many?
      narrowed.one? ? narrowed.first : nil
    end

    # Is THIS row's role the one the text is talking about?
    #
    # Containment on the normalized role, which is the safe direction: a role
    # that appears is a match, and anything else is "don't know" rather than
    # "no". Callers decide what to do with a no, and both of them treat it as a
    # reason to ask rather than a reason to act.
    #
    # Words of three letters or more, so "AI" and "I-" contribute nothing and a
    # one-letter suffix can't carry a match on its own. A role the row doesn't
    # have is unanswerable and returns false.
    # Enough of the role to say "this is that job". Half, because an ATS
    # headline abbreviates: "Application received for Principal Engineer"
    # against a row reading "Principal Engineer - AI Data and Infrastructure"
    # is the same job with the tail cut off, and refusing that would send a
    # correct note to a new application.
    SAME_ROLE = 0.5

    # ALL of it, for the other direction. Picking a row off the board with
    # nothing but a role to go on has no company to check against, so a partial
    # overlap is not enough - "Senior Backend Engineer" and "Senior Frontend
    # Engineer" share two words out of three.
    WHOLE_ROLE = 1.0

    def role_named_in?(job, text, ratio: SAME_ROLE)
      role = job.respond_to?(:role) ? job.role : nil
      words = role_words(role)
      return false if words.empty?

      said = role_words(text)
      return false if said.empty?

      (words & said).length >= (words.length * ratio)
    end

    # The board rows that answer to `name` by one of the other names written on
    # them. Compared normalized, so the entry is useful however the mail spells
    # it: "Institutional Capital Network, Inc." reaches a row written down as
    # "Institutional Capital Network".
    def by_other_name(board, name)
      wanted = normalize(name)
      return [] if wanted.blank?

      board.with_other_names.to_a.select { |job|
        Array(job.known_as).any? { |entry| normalize(entry) == wanted }
      }
    end

    # The ONE row that claims this SENDER, or nil.
    #
    # The last handle a mail leaves when it names no employer that means
    # anything - a screening vendor writing about a job he left in 2019, a
    # signature service with nothing in it but a document name. Who sent it is
    # the one fact such a mail cannot hide, and a vendor written down on a row
    # is him saying which process it belongs to.
    #
    # One row only. A vendor two applications both use says nothing about
    # which, and a beat on the wrong one is worse than a beat nobody filed.
    def resolve_by_sender(user, addresses)
      mails = Array(addresses).filter_map { |address| address.to_s.strip.presence }
      return nil if mails.empty?

      board   = JobApplication.where(user: user).with_other_names
      matches = board.to_a.select { |job| mails.any? { |mail| job.known_sender?(mail) } }
      matches.one? ? matches.first : nil
    end

    # The board row whose ROLE the text names, when exactly one does.
    #
    # A generic ATS "thank you for applying" can name a role and no company
    # anywhere in it - the classifier has nothing to put in `company` and is
    # right not to guess. Minutes later jobhunt opens the matching
    # Engineer, for that exact role. `resolve_application` takes a company and
    # only a company, so the receipt could not reach the board even with the row
    # sitting there, and 29 is the only application of the day with no
    # `acknowledged` beat on it.
    #
    # Unambiguous only, mirroring the head-word rule above: two applications
    # whose roles both appear is a coin toss, and a note on the wrong one is
    # worse than no note.
    def resolve_by_role(user, text)
      said = role_words(text)
      return nil if said.empty?

      rows    = JobApplication.where(user: user).to_a
      telling = telling_role_words(rows)
      matches = rows.select { |job|
        role_words(job.role).intersect?(telling) && role_named_in?(job, text, ratio: WHOLE_ROLE)
      }
      matches.one? ? matches.first : nil
    end

    # The role words that belong to exactly ONE row on the board, which is what
    # makes a role able to single a row out at all. `role_words` is already
    # unique per role, so the tally counts ROWS rather than mentions.
    #
    # The ratio above cannot speak to this, and containment gets WEAKER as the
    # title gets more ordinary: every word of "Software Engineer" turns up in
    # half the job mail ever sent, so the most generic title on the board wins
    # the most of it.
    #
    # Prod 51932, 1 Oct. A Workday "verify your candidate account" mail named
    # Motorola Solutions, whose row jobhunt did not open until ten minutes
    # later. Its headline named a "Software Engineer application"; the one row
    # whose whole role is "Software Engineer" was Shopify's, weeks old; the note
    # was filed there before any of it reached a model, and the briefing
    # announced Shopify.
    #
    # A word of its OWN is the test, and it is the same instrument the briefing
    # uses to tell two chore groups apart: a word two rows share cannot
    # distinguish them, and a title built entirely out of shared words
    # distinguishes nothing. Measured on the board as it stands, 54 of 98 roles
    # are built only from the common vocabulary - engineer appears on 76 of
    # them, software on 37, senior on 32 - and both fallback matches that were
    # RIGHT own a word outright: "generative" for Peregrine, "principle" for
    # National Quality Systems. Shopify's "Software Engineer" owns nothing.
    #
    # A word COUNT was tried and is wrong: `significant` drops anything under
    # three letters, so "Generative AI Engineer" counts two and a floor of three
    # refuses the very case the fallback was built for.
    #
    # `matches.one?` was already refusing the generic titles that REPEAT -
    # "Senior Software Engineer" names six rows, "Staff Software Engineer"
    # eight. This is for the ones it cannot: a generic title that happens to be
    # the only one of its kind, which 104 and 101 both are today.
    #
    # Distinctiveness is relative to the board, which is the only corpus there
    # is and a fair one at 98 rows of nearly all one discipline. It does mean a
    # nearly-empty board makes every word distinctive; a hand-kept list of
    # generic words would not rot any slower.
    def telling_role_words(rows)
      counts = rows.flat_map { |job| role_words(job.role) }.tally
      counts.filter_map { |word, rows_with_it| word if rows_with_it == 1 }
    end

    # Through Flourish so the filler words go - "and", "for", "the" - and both
    # sides are normalized the same way. Without that, "Principal Engineer - AI
    # Data and Infrastructure" counts "and" as a word of the role, and any
    # headline with an "and" in it scores a point against it.
    def role_words(text)
      Familiar::Flourish.significant(text)
    end

    def normalize(name)
      words = name.to_s.downcase.gsub(/[^a-z0-9&\-\s]/, " ").split
      words.pop while words.length > 1 && LEGAL_SUFFIXES.include?(words.last)
      words.join(" ")
    end

    def context_for(user)
      return nil if user.nil?

      board = applications(user)
      mail  = recent_mail(user)
      return nil if board.empty? && mail.empty?

      {
        url:          "#{Familiar::AppPages.url_for("/interviews")}/{id}",
        about:        "Their job applications and the mail that has arrived about them. " \
                      "`status` says where each one stands - a settled one (rejected, " \
                      "closed, offer) is still here to be talked about and can still take " \
                      "a note. `on_calendar` is each upcoming calendar entry a beat on that " \
                      "application booked, which is the whole of what ties an application " \
                      "to its calendar: a row without it has nothing there tied to it, even " \
                      "when the calendar holds an event with the company's name. `url` takes " \
                      "an application's `id`. Log a beat with add_job_note.",
        applications: board,
        recent_mail:  mail,
      }
    end

    # The whole board. `status` rides on every row (see slim_application), so a
    # settled one reads as settled rather than as one more open lead - which is
    # the only thing hiding them was buying, and it cost the ability to talk
    # about them at all.
    #
    # Uncapped on purpose: a person's job hunt is tens of rows, not thousands,
    # and a cap here would silently drop the oldest - which is exactly the class
    # of row that has just been settled.
    def applications(user)
      jobs = JobApplication.where(user: user).includes(:notes).ordered.to_a
      held = calendar_for(user, jobs)
      jobs.map { |job| slim_application(job, held[job.id]) }
    end

    def slim_application(job, calendar=nil)
      latest = job.latest_beat
      owed   = job.notes.filter_map(&:follow_up_at).min

      {
        id:          job.id,
        company:     job.company,
        role:        job.role.presence,
        status:      job.status,
        last_beat:   (latest && "#{latest.tag_label} on #{latest.occurred_at.to_date.iso8601}"),
        notes:       job.notes.size,
        # The one field that is a question rather than a fact: a follow-up in
        # the past is something they owe somebody NOW.
        follow_up:   owed&.to_date&.iso8601,
        on_calendar: calendar.presence,
      }.compact
    end

    # The upcoming calendar rows each application's notes booked, by
    # application id. A note's `agenda_item_id` is the only link between the
    # two: an invite that synced in under the company's name is a separate row
    # that no application points at, so asked whether an interview is tied to
    # its application, this is the answer and the calendar is not.
    #
    # One query for the whole board rather than one per row.
    def calendar_for(user, jobs)
      notes = jobs.flat_map(&:notes).select(&:agenda_item_id)
      return {} if notes.empty?

      items = AgendaItem.where(id: notes.map(&:agenda_item_id), start_at: Time.current..)
      items = items.where(cancelled_at: nil).index_by(&:id)
      notes.each_with_object({}) { |note, held|
        item = items[note.agenda_item_id]
        next if item.nil?

        at = Familiar::Day.now(user, at: item.start_at).strftime("%a %b %-d %-l:%M%P")
        (held[note.job_application_id] ||= []) << "#{item.name}, #{at}"
      }
    end

    # Job mail from the last month, newest first. `logged` is what makes this
    # answerable rather than merely informative: it is the difference between
    # "Netflix wrote" and "Netflix wrote and it is already on the board".
    def recent_mail(user)
      scope = user.emails.job_mail.where(timestamp: MAIL_WINDOW.ago..).ordered
      scope.limit(MAX_MAIL).map { |email| slim_mail(email) }
    end

    def slim_mail(email)
      triage = email.job_triage

      {
        email_id: email.id,
        on:       email.timestamp.to_date.iso8601,
        from:     Emails::JobTriage.sender_line(email),
        subject:  email.subject,
        headline: triage[:headline],
        kind:     triage[:kind],
        company:  triage[:company],
        logged:   triage[:job_note_id].present?,
      }.compact
    end
  end
end
