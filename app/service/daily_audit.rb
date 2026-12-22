# The nightly self-review: a Claude session that reads yesterday's Familiar traffic
# and writes up what didn't work.
#
# It runs as an ordinary Claude-mode conversation rather than anything
# bespoke, which is what makes it cheap: the whole path already exists
# (MessageIntake -> FamiliarDeliverWorker#deliver_plain -> MacAgent.deliver ->
# `claude -p` on the Mac -> streamed back into the thread). The report lands
# where the person already reads, it pushes like any other message, and replying
# to it turns the report into a working session on the spot.
#
# READ-ONLY is enforced by the machine, not by the prompt. The conversation sits
# in `permission_mode: "read"`, and the Mac's PreToolUse hook answers every call
# itself from a fixed list — reads, greps, shell pipelines, read-only git/gh,
# `prod-query.sh`, and a scratch file under /tmp — and DENIES everything else
# outright. It never posts an action-request card, because there is nobody in
# front of a 2am run to tap one.
#
# It sat in `ask`, which was never read-only and was only ever quiet by
# accident. `ask` consults `permissions.allow` and nothing else, so it
# was exactly as wide as whatever had been tapped "always allow" — and what had
# accumulated was a bare `"Bash"`, a wildcard for every shell command there is.
# Removing that (it belonged to nothing) is what made the audit start carding
# `sed -n '1,200p'` five times a run. `read` is the answer to both halves: it
# ignores the allow list, so nothing can widen it, and it recognises the
# pipelines an audit is actually built out of, so nothing has to be tapped.
module DailyAudit
  module_function

  NAME = "Daily Audit".freeze
  # `~` so it means the same repo on whichever Mac runs it.
  CWD  = "~/code/Portfolio".freeze

  # The Mini, which is always on: the audit has to run with the laptop shut.
  MACHINE = :mini

  # One thread, a fresh Claude session each day. The thread is what makes the
  # reports scrollable side by side; the session reset is what stops a month of
  # them accumulating into one context.
  # Found or made by NAME, never by "whichever thread is current". The audit is
  # a fixed place you scroll back through, so the thread has to be the same one
  # every day — and a report that lands anywhere else is a report nobody will
  # look for again.
  #
  # `mode:` is asserted on the way out for the same reason: the Mac can reply
  # naming a Familiar companion thread, and a companion thread cannot be the audit
  # however it gets nominated.
  def conversation(user)
    convo = user.conversations.find_by(name: NAME)
    return sync!(convo) if convo

    user.conversations.create!(
      name:            NAME,
      mode:            :claude,
      machine:         MACHINE,
      last_message_at: Time.current,
      metadata:        base_metadata,
    )
  end

  # Settings the audit depends on, reasserted every run. `permission_mode` is
  # the one that matters: it's togglable from the pwd bar, which only knows
  # `auto`/`ask` and writes back one of them — so a single tap leaves the next
  # unattended run in a mode that can rewrite the app while nobody's looking.
  # Reply in this thread and work in it by all means; the morning run puts it
  # back.
  def sync!(convo)
    wanted = convo.metadata.to_h.merge(base_metadata)
    convo.update!(mode: :claude) unless convo.claude?
    convo.update!(machine: MACHINE) unless convo.machine == MACHINE.to_s
    convo.update!(metadata: wanted) if convo.metadata.to_h != wanted
    convo
  end

  def base_metadata
    { "cwd" => CWD, "permission_mode" => "read", "daily_audit" => true }
  end

  # The last 24 hours, ending right now.
  #
  # Ending at `now` and not at a fixed hour, so that a run kicked by hand always
  # picks up what was just said. An audit you can't point at the last twenty
  # minutes is one you have to wait until tomorrow to use.
  #
  # It used to run two whole days and deliberately overlap, so that a fresh
  # session with no memory of last night's report could see this morning's fix
  # sitting next to yesterday's failure and not hand the problem back.
  #
  # `since:` moves the start, which is the only way to read a GAP. A run that
  # doesn't happen leaves a stretch of hours nothing has ever looked at, and the
  # next one opens 24 hours before ITSELF rather than where the last report
  # stopped — so the hours in between are skipped by both and would stay skipped
  # forever - five hours of the previous day, in one case.
  def window(user, now: Time.current, since: nil)
    local = now.in_time_zone(user.timezone)
    from  = (since ? since.in_time_zone(user.timezone) : local - 24.hours)

    from..local
  end

  # However long the window actually is, so a five-hour gap isn't handed a
  # prompt telling it to review a day.
  def span_length(span)
    minutes = ((span.last - span.first) / 60).round
    return "#{minutes} minutes" if minutes < 90

    "#{(minutes / 60.0).round} hours"
  end

  # sidekiq-cron can fire the same minute twice across a restart, so the guard
  # is a real requirement rather than belt-and-braces.
  #
  # A prompt that never reached the Mac does NOT count as having run: a failed
  # handoff leaves a row the backstop finds and stands down on, and the day then
  # has no report at all until somebody notices the absence. The backstop
  # exists for exactly the morning the audit didn't happen, and asking whether a
  # prompt was POSTED answers a different question from whether one landed.
  def already_ran?(user, convo, now: Time.current)
    midnight = now.in_time_zone(user.timezone).beginning_of_day
    scope    = convo.messages.where(direction: :outbound)
    scope    = scope.where("messages.metadata ->> 'daily_audit' = 'true'")
    scope    = scope.where(messages: { created_at: midnight.. })
    scope.where.not(messages: { state: :failed }).exists?
  end

  # Everything the audit is asked to do.
  #
  # The operational half — which tables, which columns, which script — is spelled
  # out because otherwise every run spends its first several turns rediscovering
  # it, and rediscovery is where a run quietly decides to sample instead of read
  # the lot. The judgement half is left open on purpose.
  def prompt(user, now: Time.current, since: nil)
    span  = window(user, now: now, since: since)
    reach = (
      if since
        "That window has already closed, and it is a GAP: the run that should have covered it never happened, and the reports either side of it stop at one edge and start at the other. Nothing outside those two timestamps is yours to review, however much went on there."
      else
        "That window runs right up to now, the last few minutes included."
      end
    )
    <<~TXT
      You are the daily audit for this app. Review the #{span_length(span)} from **#{stamp(span.first)}** to **#{stamp(span.last)}** (America/Denver) and write up what didn't work quite as desired. #{reach}

      REPORT ONLY, and enforced rather than asked: every tool call is answered by a hook against a fixed read-only list, and anything else is refused on the spot rather than queued — there is nobody awake to approve it. Reads, greps, shell pipelines and prod queries are yours to run freely, and you can leave a scratch file under `/tmp`. A Write or an Edit anywhere else is refused; do not retry one and do not ask a question. Do not change any code, and do not offer to until asked. If a fix is obvious, describe it precisely enough that it could be applied in one step, and stop there.

      WHERE THE DAY IS
      #{data_map}

      WHAT TO PRODUCE
      1. **Counts.** Messages per conversation AND per direction, so each companion's inbound/outbound is visible separately. Name the companion, not the id. It's one rolling window, not calendar days - don't split it at midnight, the halves aren't comparable and the boundary means nothing.
      2. **What misfired.** Anything that didn't do what the person plainly asked, answered a question wrongly, claimed something it hadn't done, fired twice, or fired never. Cite the message id for every single one - a claim without an id is not usable. Say what should have happened instead. **One section per problem, and each one opens with its status marker** - see the next point for which.

         **A reply that says a thing happened when no call did it gets a claim entry, ready to paste.** `app/service/familiar/claims.rb` lists what a reply sounds like when it reports one talent, or one spell, as done; after each round the turn checks the reply against what that turn actually called, and sends it back once to make the missing call. For each such reply, say whether an entry already caught it - the reply's `metadata->>'unbacked_claims'` names every target that was caught, and `retracted_claim` marks one that was wiped - and if none did, write the entry: the target (the talent's name, or the spell's exact name), `did`, `verbs`, `about`, and the sentence itself as an example keyed to its message id. Widen an existing entry rather than adding a second one for the same target. Write it narrowly enough that the same words about the world, about somebody else, or as a question would not match.
         **Notes left for you.** Anyone can type "Note: ..." in a Familiar thread mid-conversation, and it is filed here instead of being answered. Each is somebody pointing straight at a problem, usually the companion message it was written under, so every one becomes a finding in its own right, or part of the finding it belongs to, and never gets left out because the transcript around it looked fine:

      #{Familiar::AuditNotes.block(span, user.timezone)}

      3. **Deploys, and what they already fixed.** List which went out and when across the window. Then reconcile: **for every problem you find, check whether a deploy LATER IN THE WINDOW addressed it, and check the traffic after that deploy to see whether it actually took.**

         **The verdict goes in the HEADLINE of that problem's own section, as the first thing in it.** Lead every finding with one of these:
         - `✅` - fixed, and the traffic after the deploy proves it. Keep it to a line or two: what broke, what shipped, done. No suggested change.
         - `⚠️` - a deploy was clearly aimed at it and the thing still happened afterwards. The most important kind of item in the report. Say what shipped and what still went wrong after it.
         - `🔲` - still open. Nothing has been deployed for it.

         **There is no separate "resolved since" section, and never a second pass over the same problems at the end.** One section per problem, its status on the front of it, and that is the only place that problem is discussed. Splitting the verdicts out from the findings means re-reading the same list twice to work out which is which, and it breaks a reply written by working down the list in order.

         Order them `⚠️` then `🔲` then `✅`, so the ones that still need something come first and the settled ones don't sit between them.

         You have no memory of previous reports - a fresh session runs each time - so the deploys are the only thing telling you whether a problem is already handled. Two places to look besides the window itself: a **previous report already in this thread** may have raised it (read back before you write it up as new), and a fix may have shipped after the window closed. Either way say so and mark it `✅` rather than handing the problem back.
      4. **Backfills.** Data that should have been written and wasn't - a lookout that never fired, a chore that never advanced, a record left half-linked. Say which rows, and what the corrected value would be. Do not write them.
      5. **What to do about it lives WITH the problem**, in that problem's own section, right under the evidence: the file, the mechanism, and whether this is a one-off or something that has now failed more than once. Not gathered into a list at the end - the whole point of one-section-per-problem is that I can read a problem and reply to it in place.

         Close with a bare **priority order** if it's worth one: the open items by name, worst first, one line. A ranking, not a second telling.
      6. **Errors reported in production.** Its own section, under its own heading, after the findings and the priority order, and separate from all of it - this is what the app itself raised, not what a companion got wrong, and the two are only sometimes the same story. The window's are already grouped here, so none of it depends on going to look:

      #{errors_block(user, span)}

      Mail the app sent in the window that didn't go out, or came back:

      #{mail_block(user, span)}

      Say which of them matter: what is new, what is repeating, and for anything that ran up a real count, where it is coming from. `error_reports` holds every occurrence, so one query opens any row up and the `backtrace` says who called it. A failure marked `never announced` is one nothing has EVER said out loud, which makes it the kind nobody has seen; a single row with a null `channel` is usually just a repeat held back on purpose while the same failure was still going. Where one of these IS a problem from the sections above, say so there and don't write it up twice. If it's a short list, a short section is the right answer.
      7. **Spell speed.** Its own section, after the errors. Every spell's runs in the window are measured against that same spell's last #{Arcana::Speed::WEEKS} weeks, and these are the ones that moved. A spike is the window running slow next to the weeks just before it; a creep is a weekly median that has gone up week after week, slowly enough that no single day looks wrong:

      #{speed_block(user, span)}

      For each one, say whether it matters and why it happened. A spell that waits on a timer is slow on purpose; a creep in something that runs every minute adds up. Find the cause in what changed: a deploy, the spell's own code (`spells.updated_at`), what it is handed or reads growing (a list, a cache, a history it walks), or a slow outside call - its `cast_log_payloads` show what a run was handed and what each line did. Take a creep seriously even when it is still fast: nothing fails while it grows, so no other section of this report will ever show it. If nothing moved, one line saying so.
      8. **Feature requests.** Its own section, last. These are the gaps people asked for and a companion wrote down, still open, each in full:

      #{feature_requests_block(span, user.timezone)}

      **First, tidy the list.** Go over EVERY one, old or new, and say which should change:
      - **Merge**: two waiting on the same missing piece, so one change would answer both. Name the one that keeps its id (the older) and the title it should take, which names every ask the two hold between them.
      - **Close**: one that already exists, because it shipped after it was written, goes to `shipped`, citing the commit or code that does it. One that is no longer wanted goes to `declined`, citing the message that says so.
      - **Update**: a title that doesn't name every ask its text holds, or text that has gone stale (part of it done, or a thing it names since renamed). Give the new title or text in full.
      Each with its evidence, and only with evidence. A request that's fine as it is gets no line. If none need anything, one line saying so.

      **Then the ones worth building.** Name them best first, each in two or three lines: what it would let them do, how often the gap has actually been hit (search `messages` for the same ask in other words, not only the message it came from), and where it would live - many are a spell rather than code, and say so when one is. Check that it doesn't already exist, since a request is sometimes for something that shipped after it was written. One new in this window always gets a verdict either way; the older ones not worth building are left out without discussion.

      #{standing_rules}
    TXT
  end

  # Where everything an audit reads lives and how to read it. Shared with the
  # `/audit` builder (FeatureBuilder::Audit), which reads the same day.
  def data_map
    <<~TXT.chomp
      - `bash .claude/prod-query.sh "SQL"` is read-only and is how you reach production. Use `COPY (SELECT ... ) TO STDOUT (FORMAT csv)` for anything wide - the default table output wraps and becomes unreadable.
      - `messages` is the transcript: `direction` 0 = the person, 1 = the companion. `metadata->>'kind'` separates real turns (`familiar`, `familiar_reply`, `claude`) from receipt chips (`familiar_activity`), forms, relays and hidden invocation seeds (`metadata->>'hidden' = 'true'`). `conversation_id` tells you which companion: read `conversations.name`.
      - `metadata->'usage'->>'calls'` is how many model calls a turn took. A turn that claims something happened with no `familiar_activity` chip after it, and no proposal in `buttons`, is a turn where nothing ran.
      - `bank_transactions` is the whole ledger, both feeds in one table. An alert-sourced row (`simplefin_id` null) names the merchant in **`payee` and leaves `description` empty**, so search `payee` for a merchant, never `description` alone. What the dashboard projects is `available_balance_cents` plus every `countable` row at or after that account's `balance_date`, so whether a row is inside that window is the whole question.
      - **A record is what it is NOW, not what it was when a message was written, and almost nothing here keeps its own history.** There is no versions table, and `updated_at` is routinely overwritten by an unrelated later write - an agenda item's is stamped again when its notification fires that evening, which buries any edit made that morning. So before you write up a companion for naming a thing that "doesn't exist", check whether it was RENAMED after it spoke: `log_trackers` holds every write as `http_method` + `url` + `params`, and a `PATCH /agenda_items/<id>` carries the new name and the minute it landed. Compare a sibling row's `updated_at` too - one row in a series stamped hours after the rest is an edit.
      - **A phrase a companion tells someone to say may be one of their own commands, not a talent or a spell.** `rituals` holds each person's named routines (`user_id`, `name`, `steps`, `enabled`), run when they say the name, and `household_glossary_terms` holds the words their household taught it. Check both, for the person it was said to, before writing up an instruction as invented, and compare `created_at` with when the message went out rather than when it was written.
      - `error_reports` is every failure the app reported in its own right, one row per occurrence: `section` (where it was reported from), `error_class`, `message`, `backtrace`, `extra`, `user_id`, and `channel` - which is null when nothing was ever announced. Each row has a page of its own at `/system/errors/<id>`, which is what its Slack alert links to. `fingerprint` is the same for repeats of the same failure, so `GROUP BY fingerprint` is how you count one. `channel` is PER OCCURRENCE and repeats are deliberately held back so one incident can't fill the channel - a failure nobody was ever told about is `COUNT(channel) = 0` across the fingerprint, never a single row with a null in it.
      - `mail_deliveries` is every email the app sent, one row per attempt (a retried job leaves one per try): `kind` (`compose`, `calendar_invite`, `calendar_reply`, `password_reset`), `state` (0 sending, 1 sent, 2 failed, 3 delayed, 4 delivered, 5 bounced, 6 rejected, 7 complained), `to_addresses`, `subject`, `user_id` (who it went out for), `record_type`/`record_id` (what it was about, e.g. an `AgendaShare`), `error_class`/`error_message` for a send that failed, and `events`, the timeline of the send and every report Amazon sent back. `sent` means Amazon took it and no report has come back yet; a row still `sending` was cut off mid-send. Each has a page at `/system/mail/<id>`.
      - A job-mail seed's `What happened:` and `Kind:` lines are a triage model's reading of the mail, written before the companion saw it, and two different ones write them. `metadata->>'source' = 'job_mail_watcher'` is the personal Gmail, triaged on the Mac by `~/code/Byte/job_mail_watcher.rb` (`PROMPT_RULES`, or `SENT_PROMPT_RULES` for mail they sent). `job_mail_triage` is mail to the registered domains, triaged by `app/service/emails/job_triage.rb`. A misreading that starts in that line belongs to whichever of the two wrote it.
      - `cast_logs` is every spell run: `spell_id`, `status` (0 started, 1 cancelled, 2 success, 3 failed), `started_at` and `finished_at`, the difference being how long it took. It keeps #{CastLogArchiveWorker::RETENTION.inspect}; older runs are in `cast_log_archives`, the same columns without the payload. `payload_id` opens `cast_log_payloads`: `code`, `input_data` and `ctx`, which is what a run was handed and what each line returned.
      - Deploys are the runs of the "Deploy after merge" workflow: `gh run list --workflow "Deploy after merge" --limit 30` gives each one's commit title, result and time (UTC), and `--json headSha,conclusion,createdAt,displayTitle` adds the sha. `git log` and `git show --stat` in this repo fill in what each one actually contained - read those rather than guessing from the commit title, which is usually too terse to tell you whether a specific bug was addressed.
      - **The files in this folder may not be what is deployed.** This checkout is kept on `origin/master` by a sync that only fast-forwards, and when it can't, it stays where it was without a word. So read code as it stands on master - `git show origin/master:<path>`, `git grep <pattern> origin/master`, `git log origin/master` - and never from the working files. Before saying something didn't ship, or quoting what a method does, check it there; a report has already called a fix missing that had been live for days.
    TXT
  end

  # What every audit holds to, and what has already been looked at and
  # answered, so a fresh session doesn't raise it again.
  def standing_rules
    <<~TXT.chomp
      HARD RULES
      - **Never suggest compacting, debouncing, batching, deduping or collapsing messages or notifications. Ever.** Each notification is a real event and the person wants all of them. This is not a tradeoff to re-litigate; do not raise it in any form.
      - Do not suggest anything you have not seen evidence for in the data. No speculative hardening, no "might be worth considering".
      - If it was quiet and little went wrong, say so and stop. A short report is a correct report; padding it out to look thorough is worse than nothing.
      - Read the whole window in full. Do not sample.

      NOT FINDINGS
      These have been looked at and answered. A fresh session has no memory of that, so they are listed here; raising one again in any framing costs a section and tells me something I already know.
      - `syncevents` writing an ActionEvent whose name is the digit `1`. The lines arrive over the invocation that way and the app is logging exactly what it was handed. The sender is correct. Leave it alone.
      - Deploys not being announced in any thread. The announcement was removed on purpose, so there is nothing to compare them against.
      - **Bold** in a briefing. It is allowed and always was; what the prose rule is about is HEADINGS, sections and bullets, which turn a message about somebody's day into a document. A briefing with a few bolded words in it is fine. Worth raising only if the markup has taken over - every name and every time in turn, so the emphasis has stopped meaning anything - and then it is about that, not about bold appearing at all.
    TXT
  end

  # The window's failures, grouped, most repeated first. Rendered into the
  # prompt rather than left for the session to go and find, so the errors are in
  # the report on the run where they happened whatever else the session decides
  # to spend its reads on. An ignored failure has been looked at and set aside,
  # so it is left out.
  def errors_block(user, span)
    rows = ErrorReport.digest(span, scope: ErrorReport.where(created_at: span).where.not(
      fingerprint: ErrorStatus.ignored.select(:fingerprint),
    ))
    return "Nothing was reported in this window." if rows.empty?

    rows.map { |row|
      [
        "- **#{row[:count]}x** #{row[:layer] == "frontend" ? "FE" : "BE"}/#{row[:tag] || "untagged"} `#{row[:section]}`",
        [row[:error_class], row[:message].to_s.squish.truncate(200)].compact_blank.join(": "),
        "· #{spoken_span(row, user.timezone)} · row #{row[:sample_id]}",
        ("· never announced" unless row[:announced]),
      ].compact.join(" ")
    }.join("\n")
  end

  def mail_block(user, span)
    rows = MailDelivery.troubled.where(created_at: span).newest_first.limit(30).to_a
    return "Every mail in this window went out." if rows.empty?

    zone = user.timezone
    rows.map { |row|
      reason = row.failed? ? "#{row.error_class}: #{row.error_message}" : row.events.last&.dig("detail")
      [
        "- **#{row.label}** #{row.kind} to #{row.addresses.join(", ")}",
        "\"#{row.subject.to_s.truncate(80)}\"",
        "· #{row.created_at.in_time_zone(zone).strftime("%b %-d %-I:%M %p")}",
        ("· #{reason.to_s.squish.truncate(200)}" if reason.present?),
        "· row #{row.id}",
      ].compact.join(" ")
    }.join("\n")
  end

  # The spells that ran slower than their own history, spikes then creeps, each
  # with its weekly medians so the curve is there to read without a query.
  # Capped, because a slow database slows every spell at once and the list
  # would only say the same thing many times.
  SPEED_LIMIT = 10

  def speed_block(user, span)
    speed = Arcana::Speed.call(user, span)
    found = speed.spikes.first(SPEED_LIMIT) + speed.creeping.first(SPEED_LIMIT)
    return "No spell ran slower than its own history." if found.empty?

    found.map { |one| speed_line(one) }.join("\n")
  end

  def speed_line(found)
    spell = found.name.presence || "spell #{found.spell_id}"
    now   = duration(found.window)
    usual = duration(found.usual)
    weeks = found.weeks.map { |ms| duration(ms) }.join(", ")
    said  = (
      case found.kind
      when :median  then "spike, most runs: median #{now} against a usual #{usual}"
      when :outlier then "spike, one run: #{now} against a usual worst of #{usual}"
      else "creeping: #{now} now against #{usual} at the start"
      end
    )

    "- **#{spell}** (spell #{found.spell_id}) · #{said} · weekly medians, oldest first: #{weeks}"
  end

  def duration(ms)
    return "#{ms.round}ms" if ms < 1_000
    return "#{(ms / 1_000.0).round(1)}s" if ms < 60_000

    "#{(ms / 60_000.0).round(1)}m"
  end

  # Every request still open or planned, oldest first, the ones written in this
  # window marked so they get a verdict whatever it is. The text is whole, not
  # cut short: an ask past the cut couldn't be matched for a merge, or noticed
  # missing from the title.
  def feature_requests_block(span, zone)
    rows = FeatureRequest.live.includes(:user, :feature_builds).order(:created_at).to_a
    return "None are open." if rows.empty?

    rows.map { |row|
      about = [
        "request #{row.id}",
        row.status,
        "asked by #{row.user.first_name} #{row.created_at.in_time_zone(zone).strftime("%b %-d")}",
        ("NEW in this window" if span.cover?(row.created_at)),
        ("a build has it" if row.latest_build && !row.buildable?),
        ("from message #{row.message_id}" if row.message_id),
      ].compact.join(", ")

      "- **#{row.title}** (#{about}) #{row.body.to_s.squish.inspect}"
    }.join("\n")
  end

  # One occurrence is a time; a run of them is a stretch, and the stretch is
  # most of what says whether it is still going on.
  def spoken_span(row, zone)
    last = row[:last_at].in_time_zone(zone).strftime("%-I:%M %p")
    return last if row[:count].to_i < 2

    "#{row[:first_at].in_time_zone(zone).strftime("%-I:%M %p")} to #{last}"
  end

  # Day and clock time both: the window's edges land wherever the run did, so a
  # bare date would put them in the wrong place.
  def stamp(time)
    time.strftime("%A %B %-d, %Y at %-I:%M %p")
  end

  # Kick a run by hand:
  #
  #   DailyAudit.kick!                      # the last 24 hours, right now
  #   DailyAudit.kick!(now: 3.days.ago)     # the 24 hours before then
  #   DailyAudit.kick!(now: a, since: b)    # one exact stretch, for a gap
  #
  # The window ends at `now`, so a kick picks up what was said a minute ago.
  # That is the point of being able to kick one.
  #
  # "already ran today" is ignored here. That guard is for a cron that can fire
  # twice across a restart, and applying it to a console call would silently do
  # nothing at the exact moment someone is watching.
  #
  # Returns as soon as the message is posted — the Mac does the actual work and
  # streams the report into the thread, same as any other Claude turn.
  def kick!(user=User.me, now: Time.current, since: nil)
    run!(user, now: now, since: since, force: true)
  end

  # Post the day's prompt.
  def run!(user, now: Time.current, since: nil, force: false)
    convo = conversation(user)
    return :already_ran if !force && already_ran?(user, convo, now: now)

    # Fresh session, and it has to land before the prompt does.
    MacAgent.reset_claude_session(conversation_id: convo.id, machine: convo.machine)
    convo.update!(metadata: convo.metadata.to_h.merge("claude_session_id" => nil, "claude_session_name" => nil))

    MessageIntake.call(
      user:         user,
      conversation: convo,
      body:         prompt(user, now: now, since: since),
      metadata:     { "daily_audit" => true, "hidden" => true },
    )
    :sent
  end
end
