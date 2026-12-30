module Familiar
  module Oracle
    # Rebuilds the Responses-API `input` array from Message rows.
    #
    # We deliberately do NOT use `previous_response_id`: Rails already owns
    # every message, so rebuilding each turn means no conversation state lives
    # outside our database, compaction is a truncation rather than a protocol
    # dance, and a turn is reproducible from the rows alone.
    #
    # Direction maps to role: `outbound` is the person (including the hidden
    # seed prompts Familiar::TodayBriefing and Familiar::Stash inject), `inbound` is
    # Familiar.
    module History
      module_function

      # Safety cap. Compaction should keep threads far below this; the cap only
      # matters if compaction has been failing silently.
      MAX_MESSAGES = 100

      # Inbound kinds that represent something Familiar actually SAID. Receipt
      # chips (`familiar_activity`), action-request cards, and system/meta replies
      # are excluded: their outcomes already show up in the live context, and
      # replaying them as assistant turns teaches Familiar to narrate receipts.
      #
      # An `omen` is here for the same reason `familiar` is: it is Arcana putting words
      # in the thread, in Familiar's voice, and the person can see it and will
      # refer back to it. Being blind to it is the relay-bridge problem again -
      # asked about the thing on screen, the honest answer would be that no such
      # message exists. What it replays is the CURRENT wording, so a condition
      # that has since been resolved reads as resolved rather than as still
      # outstanding.
      PROSE_KINDS = ["familiar", "familiar_reply", "omen"].freeze

      # Cross-household bridged messages (Familiar::CompanionRelay#bridge!). These
      # are a third voice in the thread: text from the partner's companion, or a
      # copy of what we passed along to them. They render as inbound bubbles the
      # person can see and will refer back to ("what did he say?"), so leaving
      # them out made Familiar blind to half of a relay conversation — a bare
      # "tacos" with no visible question to attach it to.
      #
      # They ride as assistant turns (there's no role for a third party) with a
      # bracketed attribution prefix. Familiar::Personality's relay section tells the
      # model those brackets are system framing so it doesn't write them itself.
      RELAY_KIND = "familiar_relay".freeze

      # A "." aside — said straight to Incantation from inside a Familiar thread, and
      # answered by Incantation. A third voice again, and it has to be replayed for
      # the same reason the relay bridges do: without it the person's turn sits
      # there with no answer under it, and the next vague message gets read as
      # being about the last unanswered thing. Both halves are bracketed so
      # Familiar can see it happened, can answer "did that work?", and doesn't
      # mistake either one for something it was asked or something it said.
      SPEAK_KIND = "speak".freeze

      # The one receipt chip that DOES have to be replayed.
      #
      # A fast-pathed timer is served straight from Rails, so the model is never
      # asked and never answers - and with the chip excluded like every other
      # chip, the transcript shows the person's request with nothing after it.
      # The next vague message then gets read as being about the last unanswered
      # thing: "set a timer for 50 minutes to rotate laundry" at 10:41, "Okay!
      # What next?" at 11:30, and the reply was "Timer's set for 50 minutes, and
      # it's labeled rotate laundry!" plus a second 50-minute timer.
      #
      # Every other chip follows a real assistant turn that already says what
      # happened, which is why this is the only one.
      FAST_PATH_SOURCE = "fast_path".freeze

      # Seeds that fired rather than being tapped, and the size past which one
      # stops being an exchange and starts being a template. A job-mail
      # notification is ~3.6KB; a lookout firing is ~100 bytes. See
      # #fired_seed_standin.
      INVOCATION_KIND = "familiar_invocation".freeze
      BULKY_SEED = 1_000

      # A form card is not something Familiar SAID.
      #
      # Familiar::FormAction posts one as `kind: "familiar_reply"`, so it replays as
      # an assistant turn — and a day of chore prompts is ten of them, all
      # identical. A thread holding ten form cards against eight real replies
      # gets a correction answered with "I marked `Make Meal` off instead of
      # logging it." followed, on its own line, by "Who did: Puppy Up?" — prose,
      # no form, no metadata, copied off the ten above it.
      # The person's next message was "Huh?".
      #
      # That is the failure `drop_stale_quick_actions` already exists for:
      # whatever shape a repeated turn happens to be in becomes the house style.
      # Familiar::Compile and Familiar::IdeaDwell both skip `source: form` for related
      # reasons; this is the third place that needed to.
      #
      # It can't drop the row outright the way the receipt chips are dropped. A
      # form Familiar raised mid-conversation is a question the person answered, and
      # "yeah, that one" needs something to point at. So it survives as a
      # bracketed standin — the same device the quick-action seeds and the relay
      # bridges use — which keeps the reference and retires the template.
      FORM_SOURCE = "form".freeze

      # An image is sent as pixels EXACTLY ONCE: on the turn it arrives, which is
      # the message this build is answering. History is rebuilt from scratch
      # every turn, so replaying it would mean one photo is re-fetched by OpenAI
      # and re-billed as vision tokens on every turn for the rest of the thread.
      #
      # Afterwards it stays in the thread as a bracket carrying the id, the name
      # and WHAT IT WAS OF, so Familiar still knows a picture was there, knows what
      # was in it, and can call `view_image` with that id to actually look again
      # when the detail matters.
      #
      # The description is the point of the bracket rather than a decoration on
      # it. A filename is not something anybody remembers, so for the whole life
      # of a thread past the first turn a photo used to be an assertion that a
      # picture had existed - which meant every question touching it cost a
      # call to answer, and the ones that didn't obviously touch it got answered
      # without the picture at all. A sentence costs a few dozen tokens once and
      # carries forward for nothing.
      def build(conversation, upto:, briefing: false)
        rows = without_audit_notes(scope(conversation, upto))
        rows = drop_stale_quick_actions(rows, upto)
        rows = Familiar::Oracle::RetriedRequest.without_old_answers(rows, upto)
        rows = only_today(rows, conversation.user, upto) if briefing || standing_reminder?(upto)
        rows = without_routine_reminders(rows) if briefing || seeded?(upto)
        described = descriptions_for(rows)
        today = today_start(conversation.user, upto)
        replayed = rows.filter_map { |msg|
          current = upto.present? && msg.id == upto.id
          item = item_for(
            msg,
            replay_images: current,
            described:     described,
            current:       current,
            today:         today,
          )
          [msg, item] if item
        }
        with_notes_so_far(with_days(replayed, conversation.user, upto), upto)
      end

      # A thread running over several days reads, without these, as one long
      # conversation happening now, and what was said on an earlier day comes
      # back as how things are: that day's weather, what was due, how a thing
      # stood. Each day opens with a line naming it, so everything under it is
      # anchored to when it was said, and Familiar::Personality says how to read a
      # day that isn't this one. A thread that is all today carries none.
      def with_days(replayed, user, upto)
        days = replayed.map { |msg, _item| said_on(msg, user) }
        today = Familiar::Day.today(user, now: upto&.created_at)
        return replayed.map(&:last) if days.uniq == [today]

        replayed.each_with_index.flat_map { |(_msg, item), index|
          next [item] if index.positive? && days[index - 1] == days[index]

          [{ role: :developer, content: day_line(days[index], today) }, item]
        }
      end

      # A briefing is about the day it opens, so it hears only that day's
      # thread. Its facts block is built fresh, and a reply from an earlier day
      # replayed above it gets repeated as news, whatever the day lines and the
      # "went off" bracket say about it: an agenda item added days ago reads as
      # added this morning. Days are the ones the day lines use, so a Today
      # tapped after midnight still has the evening before it.
      def only_today(rows, user, upto)
        today = Familiar::Day.today(user, now: upto&.created_at)
        rows.select { |msg| said_on(msg, user) >= today }
      end

      def said_on(message, user)
        Familiar::Day.perceived_date(Familiar::Day.now(user, at: message.created_at))
      end

      def day_line(day, today)
        named = day.strftime("%A %-d %B")
        return "From today, #{named}:" if day >= today

        ago = (today - day).to_i
        return "From #{named}, yesterday:" if ago == 1

        "From #{named}, #{ago} days ago:"
      end

      # Weather Familiar gave on an earlier day, replayed as if it were said just
      # now, is read as the weather now.
      #
      # A 9pm forecast says "Tomorrow, Wednesday, is rainy all day". The
      # forecast moves overnight and Wednesday comes in dry, but the next
      # morning's briefing still opens "Rain's all day today", with its own
      # table under it saying otherwise. Once a "driest day" has been said, the
      # replies after it repeat it, each one taken from the last rather than
      # from any forecast.
      #
      # The reply still replays, so "you said it'd rain" has something to point
      # at, behind a bracket saying when it was said and that it's been
      # overtaken. Only what came before today: earlier the same day the
      # forecast in it is still the one there is.
      #
      # The person's own word for it gets the same bracket. "It's pouring, the
      # yard is flooded" from last night, with the lookup failing today, was
      # answered "drive - you told me it's pouring", the day after.
      WEATHER_RX = /
        \b(?:
          rain(?:y|s|ing)? | snow(?:y|s|ing)? | sleet | drizzle | showers? | storms? |
          forecast | dri(?:er|est) | dry\s+(?:day|weather|spell) | sunny | overcast | cloudy |
          pour(?:s|ing)? | flood(?:s|ed|ing)? | hail | fog(?:gy)? | windy
        )\b |
        \d\s*°
      /xi

      def today_start(user, upto)
        Familiar::Day.now(user, at: upto&.created_at).beginning_of_day
      rescue StandardError => e
        Rails.logger.warn(
          "[Familiar::Oracle::History] today_start failed: #{e.class}: #{e.message}",
        )
        nil
      end

      def dated_weather(message, body, today)
        return body if today.nil? || message.created_at.nil? || message.created_at >= today
        return body unless body.match?(WEATHER_RX)

        said = message.created_at.in_time_zone(today.time_zone).strftime("%a %-d %b at %-l:%M%P")
        who  = message.direction == "outbound" ? "weather they described" : "weather you gave"
        "[#{who} on #{said}. The weather has moved on since, so none of it is the weather now: " \
          "for that, use the forecast you're handed or look it up again, and if you can't, say " \
          "you couldn't check.] #{body}"
      end

      # Something said by name in the middle of taking notes is often about
      # them ("what was that part number?"), so that turn gets the notes so far,
      # right before the question. Only that session's turns: anywhere else
      # the notes are the one-line standin below.
      def with_notes_so_far(items, upto)
        notes = Familiar::VoiceNotes.live_for(upto)
        return items if notes.nil? || items.empty?

        items.insert(-2, { role: :user, content: Familiar::VoiceNotes.so_far(notes) })
      end

      # A note is for the nightly audit, which reads it from the table. Any
      # sign of it in the transcript reads to the model as a request, however
      # it is labelled, and gets acted on.
      def without_audit_notes(rows)
        rows.reject { |msg| Familiar::AuditNotes.note?(msg) || Familiar::AuditNotes.receipt?(msg) }
      end

      # A daily reminder that already RANG, replayed into a briefing prompt.
      #
      # Familiar::Oracle::ContextTalent#without_routine_reminders strips the everyday
      # cadences out of a briefing's facts, on the rule its own comment states:
      # what the model can't see, it can't read out, and the prompt asking for
      # it in prose has lost repeatedly. Every fired reminder is posted as
      # `kind: "familiar"`, so PROSE_KINDS replays it as an assistant turn and
      # hands straight back what the filter had just taken away.
      #
      # A seed carrying a WEATHER block and nothing else — no chores, no
      # reminders — still opens a briefing by putting two daily reminders on the
      # person's pile: correctly absent from the facts, and both rung the
      # evening before, two rows above the seed. No
      # pre-send repair can catch that: the sentence is the model's own and
      # there is nothing wrong with its shape.
      #
      # `drop_stale_quick_actions` had swallowed these bubbles most days by
      # accident — it drops everything an older seed dragged in until the next
      # thing the person SAID — so they only survive on a day someone typed
      # after the last briefing. That is what made it look rare.
      #
      # Briefing and seeded turns only. On a turn the person started, the bubble
      # is the whole answer to "did I feed the fish?" and has to stay.
      REMINDER_SOURCE = "reminder".freeze

      def without_routine_reminders(rows)
        ids = rows.filter_map { |msg| fired_reminder_id(msg) }.uniq
        return rows if ids.empty?

        routine = FamiliarReminder.where(id: ids).select { |r| Familiar::Context.routine_reminder?(r) }
        routine = routine.to_set(&:id)
        return rows if routine.empty?

        rows.reject { |msg| routine.include?(fired_reminder_id(msg)) }
      rescue StandardError => e
        # A briefing carrying one line too many is the briefing as it was
        # before this existed, and never a reason to fail the turn.
        Rails.logger.warn("[Familiar::Oracle::History] routine reminder filter failed: #{e.class}: #{e.message}")
        rows
      end

      # A turn nobody typed: a reminder or a spell set it off, and what it was
      # asked to do is the whole job. Another daily bubble rung in the same
      # minute sits right above it and reads as the thing to answer.
      def seeded?(upto)
        upto&.metadata.is_a?(Hash) && upto.metadata["kind"].to_s == "familiar_invocation"
      end

      # A reminder that rings every day asks the same thing every day, so the
      # thread before today has nothing it needs, and an earlier day's question
      # left hanging reads as the thing to answer instead of the one it rang
      # for. A one-off keeps the whole thread: it was often set in the middle
      # of the conversation it's about.
      def standing_reminder?(upto)
        meta = upto&.metadata
        seeded?(upto) && meta["source"].to_s == REMINDER_SOURCE && meta["standing"] == true
      end

      # nil for anything that is not Familiar speaking a reminder it just fired —
      # which includes the reminder's own `familiar_activity` receipt and its
      # hidden prompt seed, neither of which reaches PROSE_KINDS anyway.
      def fired_reminder_id(message)
        return nil unless message.direction == "inbound" && message.metadata.is_a?(Hash)
        return nil unless message.metadata["source"].to_s == REMINDER_SOURCE

        message.metadata["reminder_id"].presence&.to_i
      end

      # Every description in one query, keyed by blob. Built here rather than
      # looked up per message for the same reason `scope` preloads attachments:
      # a hundred replayed rows is a hundred queries otherwise, on every turn.
      def descriptions_for(rows)
        blob_ids = rows.flat_map { |msg| msg.model_image_refs.pluck(:blob_id) }.uniq
        return {} if blob_ids.empty?

        ImageDescription.where(blob_id: blob_ids).index_by(&:blob_id)
      rescue StandardError => e
        # A thread that loses its picture captions is the thread as it was
        # before any of this existed. It is never a reason to fail the turn.
        Rails.logger.warn("[Familiar::Oracle::History] image descriptions failed: #{e.class}: #{e.message}")
        {}
      end

      # Old quick-action exchanges come out of history entirely.
      #
      # Tapping Today isn't a thing anyone SAID, and the briefing that follows
      # isn't a thing anyone needs remembered - but a thread accumulates them,
      # and a run of past briefings is a worked example of how to write the
      # next one. Whatever shape they happen to be in becomes the house style,
      # which is how the same droning list of chore names survived several
      # rewrites of the instructions that forbid it.
      #
      # The most recent pair stays, so "what was that second thing?" still has
      # something to point at. Everything older is a template, not a memory.
      def drop_stale_quick_actions(rows, upto)
        seeds = rows.each_index.select { |i| quick_action?(rows[i]) }
        return rows if seeds.length < 2

        # The newest seed survives; so does the turn being answered, however it
        # was started. Everything each older seed dragged in - its briefing, any
        # chips under it - runs until the next thing the person said.
        newest = seeds.last
        drop   = Set.new
        seeds[0..-2].each { |start|
          drop << start
          ((start + 1)...rows.length).each { |i|
            break if i == newest || rows[i].direction == "outbound"

            drop << i
          }
        }

        rows.each_with_index.reject { |msg, i| drop.include?(i) && !(upto && msg.id == upto.id) }.map(&:first)
      end

      def quick_action?(message)
        message.direction == "outbound" && message.metadata.is_a?(Hash) &&
          message.metadata["familiar_action"].to_s.present?
      end

      def scope(conversation, upto)
        # Preload attachments so building multimodal user turns doesn't fire an
        # N+1 across the (up to MAX_MESSAGES) replayed rows.
        scope = conversation.messages.chronological.with_attached_files
        # Hidden is not enough: a seed is hidden too, and replayed. A withdrawn
        # message was sent again with more on the end (Familiar::Withdrawal), so
        # replaying it would put the first half in front of the model twice.
        scope = scope.where("messages.metadata ->> ? IS NULL", Familiar::Withdrawal::WITHDRAWN)
        scope = scope.where(messages: { created_at: ..upto.created_at }) if upto
        compact_at = compact_boundary(conversation, upto)
        scope = scope.where(messages: { created_at: compact_at... }) if compact_at
        # Take the most recent MAX_MESSAGES, then restore chronological order.
        scope.to_a.last(MAX_MESSAGES)
      end

      # Where history starts: the recap stamp, but never later than the message
      # being answered.
      #
      # Familiar::TurnDispatcher compacts as the first thing it does with a turn,
      # by which point the inbound row already exists — so `familiar_recap_at`
      # always lands a second or two AFTER it. Unclamped, that leaves the window
      # between the boundary and `upto` empty, and an empty `input` is rejected
      # outright by the Responses API - so a briefing that trips a compaction
      # dies on the spot with the raw API error in the thread. Every compaction
      # killed the turn that caused it.
      def compact_boundary(conversation, upto)
        at = compact_timestamp(conversation)
        return at if at.nil? || upto.nil?

        [at, upto.created_at].min
      end

      def item_for(message, replay_images: false, described: {}, current: false, today: nil)
        return voice_notes_item(message) if Familiar::VoiceNotes.notes?(message)

        body = (seed_standin(message.metadata, message.body) unless current) || message.body.to_s.strip

        if message.direction == "outbound"
          said = dated_weather(message, outbound_body(message, body), today)
          said = with_model_files(message, said)
          return user_item(message, said, replay_images, described)
        end

        return nil if body.empty?

        return { role: :assistant, content: "[Incantation] #{body}" } if speak_aside?(message)
        return { role: :assistant, content: relay_content(message, body) } if relay?(message)
        return { role: :assistant, content: form_standin(message, body) } if form_card?(message)
        return { role: :assistant, content: draft_standin(message, body) } if spell_draft?(message)
        return { role: :assistant, content: LabelPrinter::Card.standin(message) } if LabelPrinter::Card.card?(message)

        # A briefing's forecast table was put on by code, and replayed as the
        # model's own words it teaches the next briefing to write tables.
        return nil unless prose_reply?(message) || fast_path?(message)

        body = with_rows(message, rang_at(message, body))
        { role: :assistant, content: dated_weather(message, Familiar::ForecastTable.strip(body), today) }
      end

      ROW_STATES = {
        "executed"  => "done",
        "partial"   => "partly done",
        "pending"   => "waiting on a tap",
        "dispelled" => "undone",
        "failed"    => "failed",
      }.freeze

      # The checklist under a reply, as it stands now. A request that made
      # something and then acted on it is a chain of rows, sometimes with the
      # rest still lined up behind a tap, and a correction the turn after
      # ("that chore already existed") can only be handled by a turn that knows
      # which steps ran, which were undone, and which haven't happened yet.
      def with_rows(message, body)
        meta = message.metadata.is_a?(Hash) ? message.metadata : {}
        return body unless meta["talent_name"].to_s == "familiar_proposals"

        rows = Array(meta["buttons"]).filter_map { |row|
          state = ROW_STATES[row["status"].to_s]
          "#{row["label"]} (#{state})" if state && row["label"].present?
        }
        rows << "then, once those are tapped: #{Array(meta["then"]).join(", ")}" if Array(meta["then"]).any?
        return body if rows.empty?

        "#{body}\n[checklist under this reply: #{rows.join("; ")}]"
      end

      # A reminder going off is posted in Familiar's voice as a bare "Reminder:"
      # line, which says nothing about having gone off. The replies that set it
      # replay above it, usually several to its one, each saying it is still
      # set, and a later turn takes them as how things stand. The bracket is
      # the fact the bubble leaves out: this is it going off, and when - and,
      # for one that was only ever going to go off once, that it is done.
      def rang_at(message, body)
        id = fired_reminder_id(message)
        return body if id.nil? || message.created_at.nil?

        at = message.created_at
        at = Familiar::Day.now(message.user, at: at) if message.user
        said = "this reminder went off at #{at.strftime("%-l:%M%P on %a %-d %b")}"
        said += ", its only time, so it is not set any more" if one_off_reminder?(id)
        "[#{said}] #{body}"
      end

      # A reminder that has been deleted is not coming round again either.
      def one_off_reminder?(id)
        reminder = FamiliarReminder.find_by(id: id)
        reminder.nil? || !reminder.recurring?
      end

      # Notes taken out loud replay as one line saying so (Familiar::VoiceNotes):
      # the reply after them summarizes them, and the transcript itself can be
      # hours long. Notes with nothing left in them aren't replayed at all.
      def voice_notes_item(message)
        return nil if Familiar::VoiceNotes.lines_of(message).empty?

        { role: :user, content: Familiar::VoiceNotes.standin(message) }
      end

      # What a quick-action seed becomes once it's history.
      #
      # Tapping "Today" posts a ~4.5KB block of instructions as the person's
      # turn. It's hidden in the UI, so nobody sees it - but it's replayed in
      # full on every later turn, and it is IDENTICAL every time. One thread
      # had nine of them in a single day: nine copies of the same prompt, each
      # followed by that day's briefing, then the same prompt once more.
      #
      # That isn't a conversation, it's a few-shot example set, and what it
      # teaches is "answer this prompt the way you answered it the last nine
      # times". Rewriting the seed's tone changed one copy and left nine
      # demonstrations of the old voice sitting underneath it, which is why
      # tone edits appeared not to take until the thread was reset. It also
      # re-billed ~10k tokens of instructions the model already has.
      #
      # Replaced by the label they actually tapped, so the exchange still reads
      # as one ("Today" → the briefing) without re-teaching the old voice.
      # Seeds with no `familiar_action` - a lookout firing, a relay - are left alone:
      # those are short and their words are the whole point.
      #
      # NEVER the seed being answered right now (`current:`), and that exemption
      # is the whole of what goes wrong without it. This was written when a
      # Today seed was 4.5KB of pure INSTRUCTION and the day arrived separately,
      # through `get_context` - so throwing the block away cost nothing, because
      # the facts were never in it. Familiar::BriefingFacts then moved the day INTO
      # the seed body and took the lookup away, and this went on standing it in.
      #
      # What reaches the model is then one line reading "[tapped Today - asked
      # for a briefing on the day ahead]" and a hundred messages of thread.
      # Every symptom follows from that: "not much on deck from here" on a day
      # holding eight jobs, a day described as packed out of yesterday's
      # messages, and a feature request filed for the week's weather the seed
      # had supposedly carried. None of them ignored the day. None of them was
      # ever shown it.
      ACTION_STANDINS = {
        "today"       => "[tapped Today - asked for a briefing on the day ahead]",
        "checkin"     => "[tapped Check-in]",
        "affirmation" => "[tapped Affirmation - asked for one]",
        "suggest"     => "[tapped What now? - asked what to pick up]",
        # Nobody tapped this one - the thread opening is what fired it. It is
        # here rather than in #fired_seed_standin because it carries an action
        # and that branch only sees seeds with none, and because "a
        # notification fired" is the wrong thing to tell a later turn about the
        # message it opened with.
        "intro"       => "[opened a new thread - this is you introducing yourself]",
      }.freeze

      # Takes the metadata hash rather than the message so Familiar::TokenEstimator
      # can ask the same question off a `pluck` - "how big is what we send" has
      # to be answered by the thing that decides what we send.
      def seed_standin(metadata, body=nil)
        return nil unless metadata.is_a?(Hash)

        action = metadata["familiar_action"].to_s
        return fired_seed_standin(metadata, body) if action.blank?

        stand_in = ACTION_STANDINS[action] || "[tapped #{action}]"
        mood     = metadata["familiar_mood"].to_s.presence
        mood ? "#{stand_in.delete_suffix("]")}, feeling #{mood}]" : stand_in
      end

      # The same treatment for a seed nobody tapped.
      #
      # A job-mail notification posts ~3.6KB of mail and board state as the
      # person's turn, hidden from the thread, and ninety of them land in a
      # fortnight. None carries a `familiar_action`, so none of the machinery above
      # reaches them, and every one is replayed in full on every later turn.
      #
      # They are also all the SAME SHAPE - a block of facts, then the one flat
      # line that went out - which is the quick-action problem again, and bigger.
      # One thread's history held twenty-two of them against thirteen things the
      # person had actually said: a hundred-odd turns of "answer in one flat
      # sentence", sitting underneath instructions asking for a voice. That is
      # the shape the voice loses to, and it is why a tone rewrite reads as
      # having not taken.
      #
      # The REPLY is left alone - it is on screen and gets referred back to, and
      # a notification is supposed to be flat. What goes is the facts above it,
      # which were never visible and whose outcome is in the line itself.
      #
      # Only the bulky ones. A lookout firing is a hundred characters and its
      # words are the whole point of the exchange.
      def fired_seed_standin(metadata, body)
        return nil unless metadata["kind"].to_s == INVOCATION_KIND
        return check_in_standin(metadata) if metadata["source"].to_s == CHECK_IN_SOURCE
        return nil if body.to_s.length < BULKY_SEED

        "[a notification fired on its own - the reply under this is what went out]"
      end

      # A check-in is the one fired seed whose subject the NEXT turn needs. The
      # question that went out is "any word back on the take-home?", and the
      # answer to it is "sent it this morning" - which only means something next
      # to what was being kept track of. Reduced to the generic line, the reply
      # reads as small talk and whatever it changed goes unrecorded.
      CHECK_IN_SOURCE = "check_in".freeze

      def check_in_standin(metadata)
        about = metadata["about"].to_s.squish.presence
        return "[you checked in on your own - the reply under this is what went out]" if about.nil?

        "[you checked in on your own about something you were keeping track of: #{about} - " \
          "the reply under this is what went out, and what they say next answers it. If " \
          "their answer changes where it stands, record that change rather than only " \
          "acknowledging it.]"
      end

      # What the person's turn is ANSWERING, when it isn't just the last thing
      # said. Same bracketed system voice as the relay bridges and the image
      # standins, for the same reason: it's the transcript saying who a line
      # belongs to, not words anybody typed.
      #
      # Two things need it. A reply aimed at one message means the thread is no
      # longer in order — "yes, that one" three messages down answers something
      # further up, and without the quote the only reading available is the
      # nearest one. And a reply typed at a RELAYED message never came to Familiar
      # at all: it went to the person who sent it (Familiar::ThreadReply), so a
      # turn that reads it as being addressed here answers a note meant for
      # somebody else.
      def outbound_body(message, body)
        # Without the routing marker: "/j" and the bare "." are how the message
        # was ADDRESSED, not part of what was said, and the bracket already says
        # who it went to.
        if speak_aside?(message)
          return "[asked Incantation directly] #{MessageIntake.speak_words(body)}"
        end
        # It went into a Feature Builder's session (the `/feature` command, or a
        # reply to one of its messages), which answers in its own time, so it
        # isn't a turn waiting on a reply here.
        return "[sent to a Feature Builder, not to you] #{body}" if FeatureBuilder.sent_to_build?(message)
        return "[sent to the drafter of Arcana change #{message.metadata["spell_draft_id"]}, not to you] #{body}" if Scribe.sent_to_draft?(message)

        prefix = reply_prefix(message)
        prefix ? "#{prefix} #{body}".strip : body
      end

      REPLY_FRAMES = {
        "relay_in"  => ->(quote) { "replying to what #{quote["author"]} said" },
        "relay_out" => ->(_q)    { "replying to the note they passed along" },
        "familiar"  => ->(_q) { "replying to your" },
        "self"      => ->(_q) { "replying to their own earlier" },
      }.freeze

      def reply_prefix(message)
        meta  = message.metadata.is_a?(Hash) ? message.metadata : {}
        quote = meta["reply_to"]
        quote = nil unless quote.is_a?(Hash)
        peer  = relay_copy?(meta) ? meta.dig("relay_peer", "name").presence : nil
        return nil if quote.nil? && peer.nil?

        answering = quote ? %(, answering "#{quote["excerpt"]}") : ""
        return "[they sent this to #{peer} themselves#{answering}]" if peer

        frame = REPLY_FRAMES[quote["role"].to_s] || REPLY_FRAMES["familiar"]
        %([#{frame.call(quote)} "#{quote["excerpt"]}"])
      end

      def relay_copy?(meta)
        meta["kind"].to_s == RELAY_KIND && meta["source"].to_s == "relay_copy"
      end

      # The person's turn. A plain text message stays a bare string so the vast
      # majority of history is untouched; a message with image attachments
      # becomes an OpenAI Responses multimodal content array (an input_text
      # block when there's a caption, plus one input_image per image). An
      # image with no caption is still a real turn — we send the images with no
      # text rather than dropping it, which the old bare-body guard did.
      def user_item(message, body, replay_images, described={})
        return faded_item(message, body, described) unless replay_images

        images = message.model_image_sources
        return nil if body.empty? && images.empty?
        return { role: :user, content: body } if images.empty?

        content = []
        content << { type: :input_text, text: body } unless body.empty?
        images.each { |img| content << { type: :input_image, image_url: img[:url] } }
        { role: :user, content: content }
      end

      # A 3D model can't be shown to the model, so its name is what says it's there.
      def with_model_files(message, body)
        names = ModelFiles.on(message).map { |file|
          "[attached model file: #{safe_in_marker(file.filename, MAX_MARKER_NAME)}]"
        }
        [body, *names].compact_blank.join(" ")
      end

      # Already parsed on the turn it arrived, so the pixels aren't worth
      # re-sending. The turn stays in the thread as text with each image named
      # and carrying its message id, which is both what lets "that photo I sent"
      # land on something and what Familiar passes to `view_image` to see it again.
      def faded_item(message, body, described={})
        names = message.model_image_refs.map { |ref| "[image ##{message.id}: #{marker(ref, described)}]" }
        return nil if body.empty? && names.empty?

        { role: :user, content: [body, *names].compact_blank.join(" ") }
      end

      # What goes inside the bracket. The filename stays because it is sometimes
      # the only meaningful thing about a screenshot, and because a photo sent
      # before descriptions existed still has to render as something.
      #
      # Pipes rather than prose: this is the system talking, and it has to be
      # unmistakably not a sentence the person wrote. Same reasoning as the
      # relay brackets and the form standins above.
      #
      # EVERY PART OF THIS IS UNTRUSTED. The filename is whatever their phone
      # or a share sheet called the file; the description is a model's reading
      # of a picture, and a picture can contain writing. Either could carry a
      # bracket, a pipe or a newline and split one marker into what reads as
      # two, or close the marker and continue as though the rest were the
      # person talking. So the delimiters are stripped out of the contents
      # rather than escaped: there is nothing inside a marker that needs a
      # bracket, and taking them out cannot be got wrong the way an escape
      # scheme can.
      def marker(ref, described)
        found = described[ref[:blob_id]]
        name  = safe_in_marker(ref[:filename], MAX_MARKER_NAME)
        return name.presence || "image" if found.nil?

        tags = found.tag_list.filter_map { |tag| safe_in_marker(tag, MAX_MARKER_TAG).presence }.first(MAX_MARKER_TAGS)
        parts = [name, safe_in_marker(found.body, MAX_MARKER_BODY), tags.join(", ")]
        parts.compact_blank.presence&.join(" | ") || "image"
      end

      # Room for a real sentence and a real filename, and a ceiling on both.
      # `ImageDescription::MAX_BODY` already bounds what gets stored; this is
      # the second gate, for a row written before that cap or edited past it.
      MAX_MARKER_NAME = 80
      MAX_MARKER_BODY = 400
      MAX_MARKER_TAG  = 30
      MAX_MARKER_TAGS = 8

      # Anything that could end the marker early or start a second one, plus
      # every kind of line break. Replaced with a space rather than deleted so
      # two words don't fuse into one that means something else.
      MARKER_UNSAFE_RX = /[\[\]|\r\n\t]+/

      def safe_in_marker(text, limit)
        text.to_s.gsub(MARKER_UNSAFE_RX, " ").squish.truncate(limit)
      end

      # Familiar's own replies only, and only once settled. A `streaming` or
      # `failed` row is a half-written or abandoned turn; replaying it as
      # history would have Familiar continue from a sentence it never finished.
      def prose_reply?(message)
        return false unless message.state == "delivered"

        PROSE_KINDS.include?(kind_of(message))
      end

      def relay?(message)
        kind_of(message) == RELAY_KIND
      end

      def speak_aside?(message)
        kind_of(message) == SPEAK_KIND
      end

      def fast_path?(message)
        meta = message.metadata
        meta.is_a?(Hash) && meta["source"].to_s == FAST_PATH_SOURCE
      end

      def form_card?(message)
        meta = message.metadata
        meta.is_a?(Hash) && meta["source"].to_s == FORM_SOURCE
      end

      # What became of it matters as much as what it asked: an unanswered form
      # is still open and a skipped one was declined, and both read as "answered"
      # if only the question survives.
      def form_standin(message, body)
        "[form you put up: #{body.squish.truncate(80)} - #{form_state(message)}]"
      end

      def form_state(message)
        form = message.metadata["form"]
        return "unanswered" unless form.is_a?(Hash)
        return "skipped" if form["decided"].to_s == "skip"
        return "superseded" if form["status"].to_s == Familiar::Supersede::STATUS

        form["status"].to_s == "submitted" ? "answered" : "unanswered"
      end

      # `source` distinguishes the two halves bridge! writes: "relay" is the copy
      # in the RECIPIENT's thread (incoming from the partner), "relay_copy" is the
      # record in the SENDER's thread of what went out.
      def relay_content(message, body)
        meta = message.metadata.is_a?(Hash) ? message.metadata : {}
        peer = meta.dig("relay_peer", "name").presence || "their companion"

        if meta["source"].to_s == "relay_copy"
          "[you passed this along to #{peer}] #{body}"
        else
          "[relayed to you from #{peer}] #{body}"
        end
      end

      def spell_draft?(message)
        [Scribe::Card::KIND, Scribe::Card::NOTE].include?(kind_of(message))
      end

      # The drafter's card or note, with what became of the change: a card
      # replayed bare reads as something said, and an open one has to be
      # findable by its id to be revised.
      def draft_standin(message, body)
        id    = message.metadata["spell_draft_id"]
        draft = SpellDraft.find_by(id: id)
        state = draft ? draft.status : "gone"
        return "[the drafter of Arcana change #{id} said, not you] #{body}" if kind_of(message) == Scribe::Card::NOTE

        "[Arcana change #{id}, drafted for them to approve - #{state}] #{body.squish.truncate(200)}"
      end

      def kind_of(message)
        message.metadata.is_a?(Hash) ? message.metadata["kind"].to_s : ""
      end

      # Same source of truth Familiar::TokenEstimator uses, so "what we send" and
      # "how big we think it is" can't disagree about where history starts.
      def compact_timestamp(conversation)
        ts = conversation.metadata["familiar_recap_at"] if conversation.metadata.is_a?(Hash)
        return nil if ts.blank?

        Time.zone.parse(ts.to_s)
      rescue StandardError
        nil
      end
    end
  end
end
