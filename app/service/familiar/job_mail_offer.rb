module Familiar
  # One decision, made once, for job mail arriving from anywhere.
  #
  #   matched   - the familiar says it in her own voice and OFFERS to log the note.
  #               A full turn, but this is a couple of messages a week and the
  #               offer is the whole point: a beat that isn't written down while
  #               it is in front of you is one the tracker never hears about.
  #   unmatched - a plain card. A recruiter's first contact is worth SEEING,
  #               but there is no application to attach it to, so there is
  #               nothing to offer.
  #
  # It lives out here rather than inside Emails::JobTriage because the mail this
  # is FOR mostly doesn't arrive there. The ardesian.com inbox gets the ATS
  # confirmations; the replies from actual people — the recruiter naming a time,
  # the coordinator confirming it — go to the personal Gmail the Mac watcher
  # reads, and that side had no way to reach this decision. Every job-mail
  # message delivered in the first five days came from the watcher, and every
  # beat it announced was then typed onto the board by hand minutes later.
  #
  # The caller renders its own card, because the two inboxes have different
  # things to link back to and the card is the part that already works.
  module JobMailOffer
    module_function

    # `verdict` is the classifier's, symbol-keyed: kind, company, headline.
    # `occurred_at` is when the MAIL arrived, not when this ran — it becomes the
    # note's timestamp, so mail that landed on Friday and got logged on Monday
    # sits on Friday.
    def call(
      user:,
      verdict:,
      card:,
      metadata:,
      occurred_at: nil,
      email: nil,
      body: nil,
      outgoing: false)
      conversation = Conversation.for_self_initiated(user) || Conversation.default_for(user)
      return nil if conversation.nil?

      # `said` is what tells one role from another when the company holds several
      # applications. The headline and the subject are what the mail has to
      # offer; without them a second job at a known company resolves to whichever
      # row came first.
      job = JobHunt.resolve_application(user, verdict[:company], said: mail_said(verdict, metadata))
      rows = (job.nil? ? board_rows(user, verdict) : [])
      # Nothing on the board under the name the verdict gave, but the mail named
      # a ROLE. Two shapes reach this, and the role is the only handle either of
      # them leaves:
      #
      # No company at all - a generic ATS address with "thank you for your
      # interest in joining our team" gives the classifier nothing to put in
      # `company`, and it is right not to guess. See JobHunt.resolve_by_role for
      # the receipt that lost.
      #
      # A company that is simply WRONG - the board host read as the employer.
      # A Workable receipt named "OpenDataJobs", which is the board Peregrine
      # Advisors posts on, 96 seconds after the Peregrine application went out.
      # `company` was present, so the role was never asked, and the confirmation
      # opened a second application for a company that does not exist: the
      # `applied` beat on row 89 and its receipt on row 90, neither row holding
      # both halves of one application.
      #
      # `resolve_by_role` is safe to ask with a name in hand because it demands
      # the WHOLE role, exactly one match, and a role with a word of its own on
      # the board - see telling_role_words, which is there because the case
      # named here as the narrower mistake arrived two days later and was not
      # narrow. A Motorola verify-account mail filed on Shopify's row and was
      # announced as Shopify, off the two words "Software Engineer".
      # WHO SENT IT, when the name in the mail leads nowhere.
      #
      # Ahead of the role, because this one is a correction he typed and that
      # one is an inference off a few words. A background-check vendor's mail
      # names the PAST employers it is verifying - "Employer: Orca Health" - so
      # the classifier reads a company that is real, is not hiring, and is not
      # on the board, and a new row gets opened for it. The vendor written down
      # on the row whose offer it belongs to is the only thing in the mail that
      # points back at the right process.
      job ||= JobHunt.resolve_by_sender(user, sender_addresses(email)) if job.nil? && rows.none?
      job ||= JobHunt.resolve_by_role(user, verdict[:headline]) if job.nil? && rows.none?
      # The watcher hands the words over because it read the message off disk.
      # The domain inbox doesn't, and for its first week that meant the seed
      # carried no message at ALL — so the trimming habit below was never even
      # said, and what got proposed as the note was a paraphrase of the
      # headline - logging a confirmation as "Greenhouse confirmed receipt of
      # your application", which is the seed's own summary line read back. The
      # mail is right there on the email; read it.
      body = body.presence || mail_text(email)

      # No row, but a company name: the suggestion is to START one. A plain card
      # is only right when there is nothing to propose at all — mail the
      # classifier couldn't name a company for, where any row would be a guess.
      #
      # The middle case is the one a role-aware resolver creates: the company IS
      # on the board, several times, and the mail does not say which job. That
      # is not a new company and it must not propose one — it is a question, and
      # the rows are what it has to ask with.
      if job.nil?
        if verdict[:company].blank?
          return deliver_card(user, conversation, card, metadata, verdict, email: email, body: body)
        end

        ambiguous = rows.any?
        # A GUESS, FILED, rather than a question. The answer to "which of these
        # jobs" has never been "neither", and a beat that waits for one is a
        # beat that is lost: the seed goes out, the question sits in a thread,
        # and the board says an application nobody answered. On the wrong row
        # of the right company it is one `role` away from the right one, and
        # `add_job_note` moves it there - see `best_guess` for which row this
        # picks, and the `job_note_guess` stamp for what makes it movable.
        #
        # Which is why this seed carries `seed_call` like the other two. A seed
        # that only ASKS is read as a dropped call: the turn is retried with
        # "What did not happen is the CALL - make it now", and a second
        # notification goes out retracting a claim nobody made. The call to
        # make is now a real one, so there is nothing to strip.
        guess = (best_guess(rows) if ambiguous)
        pre_logged = log_arrival!(guess, email, body, occurred_at, guessed: true) if guess
        seed = (
          if ambiguous
            ambiguous_seed(verdict, rows, metadata, occurred_at, email, body, outgoing, pre_logged)
          else
            new_company_seed(verdict, metadata, occurred_at, email, body, outgoing)
          end
        )

        return CompanionDelivery.deliver_prompt(
          user:         user,
          conversation: conversation,
          seed:         seed,
          metadata:     prompt_metadata(metadata, guess, verdict, outgoing),
        )
      end

      # File the mail before the model sees any of it, so the record does not
      # depend on a call being made and a card being tapped. Everything the row
      # needs is known here; only the TAG needs reading, which is what the card
      # the seed raises is for — `add_job_note` revises this note rather than
      # adding a second.
      #
      # Unconditional. A role the mail does not NAME is not a role in doubt, and
      # gating this on `same_role?` read the two as the same thing - so the
      # beats most worth having were the ones never filed, because an interview
      # is booked, moved and confirmed by mail that names no job at all.
      #
      # Reaching here with a row means the company resolved, and
      # `resolve_application` answers without consulting the role ONLY when the
      # company holds exactly one of them, so there is no sibling for the mail
      # to belong to instead. Where the row genuinely is in doubt the company
      # holds several, `job` is nil, and the ambiguous branch above has already
      # returned.
      # A reminder is filed as one and nothing more. Read by the model it took
      # the tag of the thing it was reminding about, so a DocuSign packet
      # re-sent every day until signed went on the timeline as an offer each
      # time, announced each time. Nothing about the application changed, so
      # there is nothing to say.
      if reminder_mail?(metadata)
        reminder = log_arrival!(job, email, body, occurred_at, tag: :reminder)
        return reminder if reminder
      end

      pre_logged = log_arrival!(job, email, body, occurred_at)

      CompanionDelivery.deliver_prompt(
        user:         user,
        conversation: conversation,
        seed:         seed(verdict, job, metadata, occurred_at, email, body, outgoing, pre_logged),
        metadata:     prompt_metadata(metadata, job, verdict, outgoing),
      )
    end

    # Writes the mail onto the row and returns the note, or nil if there was
    # nothing to write with or one is already there.
    #
    # `note` is the untagged default and settles no application: nothing here
    # can tell a receipt from a rejection, and a guess would close a live one.
    #
    # Idempotent on the EMAIL — `job_triage[:job_note_id]` is the same stamp
    # `add_job_note` sets, so a mail filed by any route is left alone.
    # `guessed` says the ROW was picked rather than read off the mail, and it is
    # what lets `add_job_note` move the beat to a sibling instead of filing a
    # second one. Nothing else may move a filed mail.
    def log_arrival!(job, email, body, occurred_at, guessed: false, tag: :note)
      return nil if email.nil? || body.blank?
      return nil if email.job_triage[:job_note_id].present?

      note = job.notes.create!(
        body:        body,
        tag:         tag,
        occurred_at: email.timestamp || occurred_at || Time.current,
        source:      "Email",
        url:         Rails.application.routes.url_helpers.email_url(id: email.id),
      )
      stamp = { job_note_id: note.id }
      stamp[:job_note_guess] = true if guessed
      email.update!(job_triage: email.job_triage.merge(stamp))
      job.touch_activity!
      note
    rescue StandardError => e
      # The seed is worth more than this is: a row that will not save should
      # not cost the turn that was about to go out.
      Rails.logger.warn("[Familiar::JobMailOffer] could not log the arrival: #{e.class}: #{e.message}")
      nil
    end

    # A seed is INSTRUCTIONS, not a message. `hidden: true` with the
    # `familiar_invocation` kind is what every other self-initiated path uses
    # (check-ins, reminders, lookouts) and what keeps it out of the thread.
    #
    # Carrying the card's `kind: :system` here instead printed the entire seed
    # — framing, instructions and the full text of the email — into the
    # conversation as a message addressed to them.
    def prompt_metadata(metadata, job, verdict, outgoing)
      base = metadata.slice(:source, :sender, :subject, :email_id, :job_kind)
      base = base.merge(job_application_id: job.id) if job
      base.merge(
        kind:       :familiar_invocation,
        hidden:     true,
        seed_label: seed_label(job, verdict, outgoing),
        # This seed is two instructions and the second one is the point. Saying
        # so here is what lets Turn#start_over? tell "she answered in prose"
        # from "she had nothing to do" — a reply saying exactly what the mail
        # said, calling nothing, leaves the beat off the board entirely.
        seed_call:  job ? :add_job_note : :add_job_application,
        # Both, always: a seed built against a row still opens a SEPARATE
        # application when the mail names a different role (see `seed` above),
        # and one built without a row can find the row itself was made in the
        # meantime. Nothing else on this turn is this seed's business - see
        # Familiar::Oracle::Turn#seed_talents.
        seed_talents: %i[add_job_note add_job_application],
      )
    end

    # What this seed is ABOUT, in the words a failure would have to use. The
    # seed itself is instructions and its first sentence is not a subject, so
    # a turn that dies has nothing to name unless it is told — see
    # Familiar::Oracle::Turn#failure_body. Without it, "Something went wrong on my
    # end" is the entire record of a mail already marked read upstream.
    def seed_label(job, verdict, outgoing)
      company = job&.company.presence || verdict[:company].presence
      return "that email" if company.blank?

      outgoing ? "your email to #{company}" : "the email from #{company}"
    end

    # Every row already on the board under the name the verdict gave, and none
    # when it gave no name. Read once, because it decides both whether to fall
    # back to the role and, failing that, whether the seed asks WHICH row or
    # proposes a new company.
    def board_rows(user, verdict)
      return [] if verdict[:company].blank?

      JobHunt.applications_for(user, verdict[:company])
    end

    # Which of several rows at one company a mail most likely belongs to, with
    # nothing in the mail to say.
    #
    # A live row before a settled one: a company that said no to one
    # application and is writing about another is the ordinary shape of this,
    # and a beat landing on the closed row is the one guess that reads as
    # nonsense. Within that, whatever moved most recently - a process in
    # motion is what mail is about.
    def best_guess(rows)
      rows.min_by { |row| [row.dead? ? 1 : 0, -row.engaged_at.to_i, -row.id] }
    end

    # A CARD WITH NOTHING TO DO ON IT STILL HAS TO BE WORTH READING.
    #
    # This posted the caller's card alone, and on the branch it serves - mail
    # the classifier could name no company for - that card is the subject line
    # wearing three hats: a heading, a bold repeat and an italic kind. A
    # recruiter's first contact came through as `Backend Engineer` three times
    # over and a sender address, with no link and nothing to press.
    #
    # The two things it was missing were already in this method's reach. The
    # mail has a page, because `Emails::StoreRaw` kept a copy before any of this
    # ran; and `body` is the mail's own words, read for the seed and then thrown
    # away on this branch. Neither is a new capability - they are what the
    # matched branch has had all along.
    def deliver_card(user, conversation, card, metadata, verdict, email: nil, body: nil)
      text = [card, opening_line(body), read_link(email)].compact_blank.join("\n\n")

      CompanionDelivery.deliver_plain(
        user:         user,
        conversation: conversation,
        text:         text,
        metadata:     metadata,
        push_title:   verdict[:headline].presence || metadata[:subject],
      )
    end

    # The first line of the mail that says something.
    #
    # A greeting is the first line about as often as not, and `Hi Rocco,` is no
    # more use than the subject echoed back - so the quote starts below it. Long
    # enough to carry the ask, short enough that the push preview still shows
    # most of it.
    # `JobNote::GREETING` is the one definition. The timeline asks the same
    # question of a beat with no summary on it, and two copies of a regex like
    # this is how one of them quietly stops matching "Good afternoon".
    QUOTED = 220

    def opening_line(body)
      lines = body.to_s.split("\n").map(&:strip).reject(&:empty?)
      said = lines.find { |line| !line.match?(JobNote::GREETING) }
      return nil if said.blank?

      "> #{said.truncate(QUOTED)}"
    end

    # Nil when nothing kept a copy - see `mail_url`. A link that 404s is worse
    # than the card without one.
    def read_link(email)
      return nil if email.nil?

      "[Read the mail](#{mail_url(email)})"
    end

    # A subject that SAYS it is a reminder: "Reminder: iCapital Onboarding",
    # "Reminder - Background Check Needed", "Friendly reminder". Read off the
    # subject rather than asked of the model, which is what kept filing them as
    # whatever they were reminding about. A reply ("Re: Reminder: ...") is a
    # person writing back, and is left to the model.
    REMINDER_SUBJECT = /\A\s*(?:\[[^\]]*\]\s*)?(?:friendly\s+)?reminder\b/i

    def reminder_mail?(metadata)
      metadata[:subject].to_s.match?(REMINDER_SUBJECT)
    end

    # Is this mail about THAT row's job, as far as anything here can tell?
    #
    # A blank role cannot disagree with anything. Otherwise `role_named_in?`,
    # whose false means "these words do not name this role" — true both for a
    # mail about a different job and for one naming no job at all. Callers must
    # treat it as "cannot tell", never as "no".
    def same_role?(job, verdict, metadata)
      job.role.blank? || JobHunt.role_named_in?(job, mail_said(verdict, metadata))
    end

    # The words the mail offers for telling one role from another.
    def mail_said(verdict, metadata)
      [verdict[:headline], metadata[:subject]].compact_blank.join(" ")
    end

    # A seed, not a card: the familiar reads it and speaks. Everything she needs rides
    # on it so the turn costs no lookups — see Familiar::BriefingFacts for why a
    # self-initiated turn that has to go and fetch things is the one that
    # wanders off the subject.
    def seed(verdict, job, metadata, occurred_at, email, body=nil, outgoing=false, pre_logged=nil)
      # Whether the ROLE matches is a separate question from whether the company
      # does, and the opening line used to answer both at once.
      #
      # Three roles at one company in a day: the seed said "it belongs to an
      # application already on their board", printed the board's role on one
      # line and the mail's on another, and the model filed two other jobs onto
      # one row. The company match is a fact; the rest is for
      # the reader to check, so it is stated as a question rather than settled
      # in the first sentence. add_job_note refuses it outright either way.
      #
      # Against the subject as well as the headline, the same words the row was
      # resolved with: a rejection's headline names no role ("moving forward
      # with other candidates") while the subject names it in full, and the seed
      # calls the very job it is about a different role.
      same_role = same_role?(job, verdict, metadata)
      [
        (
          if outgoing && same_role
            "#{sent_opener(job.company)} It belongs to an application already on their board."
          elsif same_role
            "Job mail just arrived, and it belongs to an application already on their board."
          else
            # Asks rather than asserting, because `same_role?` being false does
            # not mean the roles DIFFER — an ATS confirmation naming no role at
            # all reaches here too, and that is the common case. Stating it as a
            # different role and ordering `add_job_application` opens a
            # duplicate row for the job the mail was the receipt for.
            #
            # ONCE is a fact rather than a hedge. `resolve_application` hands
            # back a row without consulting the role ONLY when the company holds
            # exactly one of them (`rows.one?`); every other path through it
            # requires the role to be named, which is the same test `same_role`
            # just failed. So arriving here means one row, and all 17 firings in
            # prod bear that out - one row, every time.
            #
            # Which is why a differing TITLE is not evidence of a second
            # application. The board's title comes from the posting and the
            # mail's from the ATS, and one job is routinely written both ways.
            # EasyLlama 95 reads "Founding Platform Engineer -- Ruby on Rails",
            # off LinkedIn; Ashby rejected "Staff Software Engineer, Platform".
            # The old wording called that a SEPARATE application and ordered one,
            # so row 107 was opened and closed as rejected for a job nobody ever
            # applied to twice - leaving the row that WAS rejected reading active.
            "#{outgoing ? sent_opener(job.company) : "Job mail just arrived."} Their board " \
              "has this COMPANY on it ONCE, for the role below - but nothing in this mail " \
              "says whether it is about that job. Add the note to the row below. A title " \
              "that reads differently is not a second application: the board's title comes " \
              "from the posting and the mail's from the ATS, and one job is routinely " \
              "written both ways. Open a SEPARATE one with `add_job_application` only if " \
              "the mail itself says they applied to something ELSE there."
          end
        ),
        "",
        "Company: #{job.company}#{" (#{job.role})" if job.role.present?}",
        "Status on the board: #{job.status}",
        "Link: #{job_url(job)}",
        *mail_facts(verdict, metadata, occurred_at, email, body, outgoing),
        "",
        instruction(job, occurred_at, email, body, outgoing, pre_logged),
      ].compact.join("\n")
    end

    # What to DO with it. Two things, in this order, and neither of them is
    # asking permission: `add_job_note` is a level-2 talent, so calling it FILES
    # the beat and draws a pre-checked row they can untick. Asking in prose
    # first produces a sentence they then have to answer, which is a second
    # round trip for something the row already shows.
    def instruction(job, occurred_at, email, body, outgoing=false, pre_logged=nil)
      [
        (
          if outgoing
            "Say in ONE short sentence what they said in it - they wrote it, so don't " \
              "explain it back to them, just name the beat. Do not paste any of it into " \
              "your reply; the card carries it. You can link the row as #{job_url(job)}."
          else
            "Say in ONE short sentence what this mail actually says - they have not read it, " \
              "so lead with the substance rather than that mail arrived. NAME THE COMPANY in " \
              "it: this sentence is the notification, and it lands on a lock screen with none " \
              "of the card beside it, so a beat with no company attached could be any of the " \
              "applications they have open. Do not quote it back " \
              "at them and do not paste any of it into your reply; the card carries it." \
              "#{JobMailRules.times} " \
              "You can link the row as #{job_url(job)} if it reads naturally" \
              "#{", or the mail itself as #{mail_url(email)}" if email.present?}. One link, " \
              "not both."
          end
        ),
        "",
        "#{pre_logged ? filed_instruction : "Then CALL add_job_note"}" \
        "#{log_hint(occurred_at, email)} - do not offer to, do not ask " \
        "first. Pick the `tag` that matches what actually happened; a rejection, an offer " \
        "or a withdrawal also settles the application, which is correct when the mail says " \
        "so.#{JobMailRules.booking}#{JobMailRules.plain}" \
        "#{JobMailRules.outgoing_tag(outgoing)}#{JobMailRules.note(body)}",
      ].join("\n")
    end

    # Replaces the "CALL add_job_note" opener when `log_arrival!` has already
    # filed the mail. Both halves are load-bearing: the turn must not report the
    # filing as its own doing, and it must not treat the beat as handled and
    # skip the call, which would leave every mail on the board untagged.
    def filed_instruction
      "The mail is already filed on that row as a plain note, so nothing is lost either " \
        "way and there is no news in that - do not mention it. What is missing is what KIND " \
        "of beat it was, and that needs reading. CALL add_job_note to set it"
    end

    # Mail from somewhere with no row yet. Same shape as the matched seed, and
    # the same refusal to ask in prose — the card is the question either way.
    def new_company_seed(verdict, metadata, occurred_at, email, body=nil, outgoing=false)
      [
        (
          if outgoing
            "#{sent_opener(verdict[:company])} That company is NOT on their board yet."
          else
            "Job mail just arrived from a company that is NOT on their board yet."
          end
        ),
        "",
        "Company: #{verdict[:company]}",
        *mail_facts(verdict, metadata, occurred_at, email, body, outgoing),
        "",
        "Say in ONE short sentence what this mail actually says - they have not read it. " \
        "Do not quote it back at them and do not paste any of it into your reply." \
        "#{JobMailRules.times}",
        "",
        "Then CALL add_job_application with that company - do not offer to, do not ask " \
        "first. It is a level-2 talent, so it opens the row on arrival and draws a " \
        "pre-checked line they can untick. " \
        "Give it the `role` if the mail names one, the `tag` that matches what happened, " \
        "and#{log_hint(occurred_at, email).presence || " the time it arrived"}." \
        "#{JobMailRules.plain}#{JobMailRules.note(body)}",
      ].compact.join("\n")
    end

    # The company is on the board more than once and the mail does not say which
    # job. Every row is named, because that is the whole of what has to be
    # decided and the answer is in the mail's own words more often than not.
    def ambiguous_seed(verdict, rows, metadata, occurred_at, email, body=nil, outgoing=false, filed=nil)
      listed = rows.map { |row|
        mark = (" <- filed here" if filed && row.id == filed.job_application_id)
        "  - #{row.role.presence || "(no role recorded)"} - #{job_url(row)}#{mark}"
      }

      [
        (
          if outgoing
            "#{sent_opener(verdict[:company])} That company is on their board " \
              "#{rows.size} times, for different jobs."
          else
            "Job mail just arrived for a company that is on their board " \
              "#{rows.size} times, for different jobs."
          end
        ),
        "",
        "Company: #{verdict[:company]}",
        "On the board:",
        *listed,
        *mail_facts(verdict, metadata, occurred_at, email, body, outgoing),
        "",
        "Say in ONE short sentence what this says.#{JobMailRules.times} " \
        "Then CALL add_job_note" \
        "#{log_hint(occurred_at, email)} with `role` naming WHICH of those jobs it is - the " \
        "mail usually says, in the subject or the first line. Where it genuinely does not, " \
        "name the row it is already filed on and SAY which one you went with in your " \
        "sentence, so they can move it if it is wrong.#{JobMailRules.note(body)}",
        "",
        "#{filed ? "The mail is already on the marked row above" : "The mail is not on the board yet"}" \
        ", and `role` is what settles it: a row that is not the marked one MOVES the beat " \
        "there rather than filing a second copy. What is missing either way is what KIND of " \
        "beat it was, so the call still has to be made.",
      ].compact.join("\n")
    end

    # What the mail IS, the same way in all three seeds. The handle the note gets
    # pinned to is stated as a fact here rather than only inside the instruction
    # that uses it.
    def mail_facts(verdict, metadata, occurred_at, email, body, outgoing)
      [
        "What happened: #{verdict[:headline]}",
        "Kind: #{verdict[:kind]}",
        invite_line(email),
        "Subject: #{metadata[:subject]}",
        "#{outgoing ? "To" : "From"}: #{metadata[:sender]}",
        (if email.present?
           "Email id: #{email.id}"
         else
           "#{outgoing ? "Sent" : "Arrived"}: #{occurred_at&.iso8601}"
         end),
        ("Mail: #{mail_url(email)}" if email.present?),
        message_block(body),
      ].compact
    end

    # The slot from the mail's calendar part, which is often the only place it
    # is written: a booking whose body is a reschedule link and a LinkedIn URL
    # reads as an interview being arranged, and gets filed as a note with no
    # time. Stated in their own zone with the offset spelled out, which is the
    # shape `follow_up_at` takes, and led by the day it is from now when that's
    # today, tomorrow or yesterday, so the push copies the word rather than
    # working it out.
    def invite_line(email)
      invite = email&.calendar_invite
      return nil if invite.nil?

      zone = email.user&.timezone || ::User.timezone
      starts = invite[:starts_at].in_time_zone(zone)
      ends = invite[:ends_at]&.in_time_zone(zone)
      length = ((ends - starts) / 60).round if ends && ends > starts
      what = invite[:cancelled] ? "CANCELLATION of the booking at" : "invite, booked for"
      day = relative_day(starts.to_date, ::Time.current.in_time_zone(zone).to_date)
      [
        "Calendar #{what}: #{"#{day}, " if day}#{starts.strftime("%A %b %-d, %-l:%M%P %Z")} (#{starts.iso8601})",
        (" for #{length} minutes" if length),
        (" at #{invite[:location]}" if invite[:location]),
      ].join
    rescue StandardError => e
      Rails.logger.warn("[Familiar::JobMailOffer] no invite for email #{email&.id}: #{e.class}: #{e.message}")
      nil
    end

    def relative_day(date, today)
      { -1 => "yesterday", 0 => "today", 1 => "tomorrow" }[(date - today).to_i]
    end

    # Who WROTE the mail, where the answer is "they did".
    #
    # "They just SENT this" was the whole of it, and `they` in that sentence can
    # mean either party. His own reply to Reserv - "I'm so sorry... can we
    # reschedule" - came back to him as "Reserv asked to reschedule because of a
    # funeral conflict", and was tagged as a thing waiting on him. Naming the
    # RECIPIENT is what takes the choice away: with the company on the receiving
    # end of the sentence there is nobody else left to have written it.
    def sent_opener(company)
      to = company.to_s.strip.presence

      "They just SENT this#{" TO #{to}" if to} - the words below are THEIRS, " \
        "not the company's."
    end

    # The row on the board, so a reply and a receipt can both point at it.
    # Who the mail came from. `from` is THEM on an inbound row - see
    # Emails::StoreRaw - and nil for an outgoing one, where the sender is him.
    def sender_addresses(email)
      return [] if email.nil?

      Array.wrap(email.from).filter_map { |mailbox| mailbox.to_h.symbolize_keys[:address].presence }
    end

    def job_url(job)
      "#{AppPages.url_for("/interviews")}/#{job.id}"
    end

    # The mail itself. Only exists once Emails::StoreRaw has kept a copy — mail
    # announced without one has nothing to link to and the seed says nothing
    # about it, rather than promising a page that would 404.
    def mail_url(email)
      Rails.application.routes.url_helpers.email_url(id: email.id)
    end

    # Trimmed the way the Mac watcher trims what it reads, so a seed looks the
    # same whichever inbox it came from. Capped at the same 4k: past that it is
    # quoted thread, and the model is told to drop that anyway.
    MAX_BODY = 4_000

    # The mail's own words, off the copy on S3. Soft on purpose — a beat
    # announced without its message is worth far more than one not announced at
    # all, and this runs inside the delivery path.
    def mail_text(email)
      return nil if email.nil?

      text = email.text_body.to_s.gsub(/\r\n?/, "\n").gsub(/[ \t]+$/, "")
      text.gsub(/\n{3,}/, "\n\n").strip.presence&.first(MAX_BODY)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::JobMailOffer] no body for email #{email.id}: #{e.class}: #{e.message}")
      nil
    end

    # The mail itself, fenced so the end of it is unambiguous. Absent when it
    # couldn't be read off disk, which is a soft failure upstream — the offer is
    # still worth making from the headline alone.
    def message_block(body)
      return nil if body.blank?

      fence = "--- the message, for the NOTE only. " \
              "Its today/tomorrow mean the day each part was written, not today ---"
      ["", fence, body, "--- end ---"].join("\n")
    end

    # Which handle the note should be pinned to. An email we hold gets its id,
    # which buys the sender, a link back, and the stamp that stops the same mail
    # reading as outstanding forever. Mail we only heard about gets the arrival
    # time alone — worth passing on its own, because "now" is wrong the moment
    # they answer the offer tomorrow morning.
    def log_hint(occurred_at, email)
      return " with email_id #{email.id}" if email.present?
      return "" if occurred_at.blank?

      " with occurred_at #{occurred_at.iso8601}"
    end
  end
end
