module Familiar
  # What kind of moment this conversation is in, as four numbers.
  #
  # **This is the whole mood system.** The pet's face is chosen here, on every
  # familiar turn, by reading the conversation and taking the nearest face to what
  # was read (Familiar::Faces::INDEX). One small model call, off the turn.
  #
  # Two things used to do this job and both are gone. The model led its reply
  # with a `[[mood:]]` marker that Turn parsed off the front, or called a
  # `set_mood` talent - and when it did neither, which was often, a `.sample` from
  # a three-item "pleased" list fired the moment a talent succeeded. What that
  # bought: a reply saying "*sad*" about a rejection, with the pet putting its
  # glasses on because the toss came up `nerd`.
  #
  # Asking the model to also be its own mood ring cost 4kb of face vocabulary in
  # every prompt, a tool call it spent a round on, a regex on the front of every
  # reply, and it still missed. Reading the conversation afterwards is a smaller
  # question asked of a smaller prompt, and it is asked every time.
  #
  # ---- why a model call rather than a lexicon ------------------------------
  #
  # Because the thing being measured is what a stretch of conversation MEANS,
  # and every word-list version of this gets "Corporate Talents rejected me" and
  # "I rejected the null hypothesis" the same. It is also the cheapest call in
  # the app by a distance - eight trimmed messages and four numbers back, next
  # to the ~80k-token turns beside it - and it is asynchronous, so nothing
  # waits on it. The reply has already landed by the time this runs; the face
  # arriving a moment later is how an ambient thing should arrive anyway.
  module Sentiment
    module_function

    MODEL = "gpt-5.4-mini".freeze

    # Enough to have a shape rather than a single sentence. A run of one-word
    # logging messages says almost nothing on its own, and the turn that
    # actually set the tone is usually a few back.
    WINDOW = 8

    # A long message contributes its opening, not its whole self: the mood of a
    # paragraph is in how it starts, and carrying all of it would make the
    # cheapest call in the app one of the more expensive ones.
    MAX_CHARS = 320

    # ...and what ends an exchange, because WINDOW is a count with no clock on
    # it. `strain` is friction in THIS exchange, and the 7 Oct morning briefing
    # was read over a window whose four oldest lines were the night before at
    # 11:37pm, where he had twice told Byte its voice still wasn't landing.
    # Three one-line notifications overnight is all it takes to hold an argument
    # in frame six hours later, and the pet woke up wearing it.
    #
    # So the transcript stops at the first silence longer than this, counting
    # back from the newest. Longer than any pause inside one conversation -
    # a meeting, lunch, an afternoon out - and shorter than the shortest gap
    # that means they went and lived their day and came back to a new one.
    EXCHANGE_GAP = 3.hours

    # What the ACTION does to the reading. A tool call is its own small event
    # with its own place on these axes, and the answer is the room BLENDED
    # toward it - not the room plus a constant.
    #
    # The difference matters and cost a rewrite to notice. As deltas, a failed
    # call added to `weight`, so a miss during an already-heavy conversation
    # pushed the reading past `sad` and into `crying`: the pet wept because a
    # camera didn't return a frame. A blend pulls toward the event instead, so
    # a failure lands where a failure belongs however heavy the room is.
    #
    # ACTED is where "I did the thing for you" sits: warm, light, low stakes.
    # Doing something for someone is the most expressive moment there is and a
    # pet that just did it and looks blank is the flat-faced machine this whole
    # system exists to avoid.
    #
    # **It does not touch `weight` AT ALL, and that is the load-bearing zero.**
    # Having successfully written a row does not change how much is at stake
    # for the person. Pulling weight down toward "this was a small favour" is
    # what put `surprised` on a rejection - the reading slid off `sad` into the
    # mid-weight faces because the errand was small, which is an opinion about
    # the errand being applied to their news. Weak on the rest for the same
    # reason: it should colour a flat moment, never argue with a heavy one.
    ACTED_POINT = { warmth: 0.85, play: 0.45, weight: 0.20, strain: 0.05 }.freeze
    ACTED_PULL  = { warmth: 0.25, play: 0.25, weight: 0.0, strain: 0.3 }.freeze

    # MISSED is "that didn't work": mildly bad, a bit frustrating, and NOT a
    # big deal. Here `weight` DOES move, and toward the middle, because that is
    # the honest size of a failed tool call - it is also what keeps a miss
    # during a heavy conversation out of the grieving faces. As a delta this
    # ADDED to weight and the pet wept because a camera didn't return a frame.
    #
    # Strong on every axis, because a failure is the loudest thing that
    # happened in the turn - otherwise a gleeful laugh lands over "I couldn't
    # get a frame from the backyard camera".
    MISSED_POINT = { warmth: 0.25, play: 0.15, weight: 0.40, strain: 0.65 }.freeze
    MISSED_PULL  = { warmth: 0.6, play: 0.5, weight: 0.5, strain: 0.7 }.freeze

    PROMPT = <<~TXT.freeze
      You read the mood of a conversation and answer with four numbers. Nothing else.

      Each is 0.0 to 1.0, one decimal place:

        warmth - how good this moment is FOR THEM. 0 is bleak, 0.5 is flat or
                 ordinary, 1 is delighted. News they are receiving counts, and
                 it counts BOTH WAYS. Being turned down for something they
                 wanted is low warmth even when they are calm about it. A step
                 forward in something they are working toward - an application
                 going out, a company writing back, a time getting booked, a
                 thing they were waiting on arriving - is genuinely GOOD news,
                 high warmth, even when it is routine and even when they have
                 not said anything about it.
        play   - how light it is. 0 is dead earnest, 0.5 is ordinary chat, 1 is
                 mucking about, jokes, silliness.
        weight - how much is at stake in THIS moment. 0 is trivial admin (a
                 list, a timer, a light on). 1 is something that genuinely
                 matters - a loss, a result they were waiting on, a decision
                 that costs them something. Judge the EVENT, not the subject
                 it belongs to: a routine confirmation that something was
                 received is a small moment however much the thing it concerns
                 matters to them.
        strain - friction in THIS exchange, between them and the companion.
                 0 is none. 1 is fed up with you, snapping, repeating
                 themselves because they weren't heard.

      Read the whole stretch but weight the END of it: the last thing they said
      is the moment being described. Judge the PERSON's state, not the
      companion's - the companion's lines are context for what they were
      responding to.

      Sometimes nobody said anything and the last line is the companion
      delivering news on its own. The transcript says so at the end when that
      is what happened. Then THAT line is the moment: read the news in it.
      strain is 0, because there has been no exchange to have friction in. And
      anything further up has already been delivered and reacted to - it is
      background, not the thing being described again.

      warmth and weight are independent. A calm sentence about a hard thing is
      low warmth and high weight. An excited sentence about nothing much is high
      warmth and low weight.

      Pressure from their own life is NOT strain. Someone stressed, ill,
      worried, grieving or worn down, who is talking to you perfectly civilly,
      is LOW strain and HIGH weight with low warmth. strain only rises when the
      friction is with YOU - being fed up with the answers, having to say it
      twice, snapping at the companion itself.

      Answer with only this object, no prose, no code fence:
      {"warmth":0.0,"play":0.0,"weight":0.0,"strain":0.0}
    TXT

    # nil means "couldn't read it" and is a real answer - the caller falls back
    # rather than inventing a mood off a failed call.
    #
    # `mood_session` is a turn whose reading the Mini already started, the
    # moment its model replied (see head_start). Collecting that one is the
    # whole call; anything else is read here, Claude first.
    def read(conversation, unprompted: false, mood_session: nil)
      transcript = transcript_for(conversation, unprompted: unprompted)
      return nil if transcript.blank?

      result   = (::Familiar::Oracle::ClaudeClient.mood_reading(mood_session) if mood_session)
      result ||= ::Familiar::Oracle::Fallback.reader(MODEL).stream(
        instructions: PROMPT,
        input:        [{ role: :user, content: [{ type: :input_text, text: transcript }] }],
      )
      record_usage(result, conversation)
      return nil unless result[:ok]

      reading = parse(result[:text])
      unprompted ? unexchanged(reading) : reading
    rescue StandardError => e
      Rails.logger.warn("[Familiar::Sentiment] read failed: #{e.class}: #{e.message}")
      nil
    end

    # How much closer the new face has to be before the pet actually changes it.
    #
    # This runs every turn now, so without a margin the face twitches: two
    # readings a sentence apart land 0.05 either side of a boundary and the pet
    # flips between two nearly-identical expressions for no reason anybody
    # watching could name. A face that changes unprompted reads as a glitch -
    # that is the lesson of the old cycler job, and running on every turn is
    # exactly the condition that brought it back.
    #
    # Compared against where the CURRENT face sits rather than against the last
    # reading, because the current face is the thing on screen and the only
    # thing a change is visible against.
    STICKY_MARGIN = 0.02

    def later(conversation, acted: false, landed: true, unprompted: false, mood_session: nil)
      return unless readable?(conversation)

      ::FamiliarSentimentWorker.perform_async(conversation.id, acted, landed, unprompted, mood_session)
    end

    # What the Mini needs to read the mood itself, as soon as the turn's model
    # replies: the transcript up to now, and what to end it on. The reply is
    # added on the Mini as the last "Companion:" line, cut like line_for cuts.
    # By the time the reply is delivered and this worker runs, the reading is
    # done or nearly, and nothing waited on it.
    def head_start(conversation, unprompted: false)
      return nil unless readable?(conversation)

      {
        system:     PROMPT,
        transcript: transcript_for(conversation),
        note:       (UNPROMPTED_NOTE if unprompted),
        max_chars:  MAX_CHARS,
      }
    end

    # Runs in the worker, on every familiar turn.
    def settle!(conversation, acted: false, landed: true, unprompted: false, mood_session: nil)
      return unless readable?(conversation)

      reading = read(conversation, unprompted: unprompted, mood_session: mood_session)
      # Nothing came back. The pet keeps the face it has, which is the honest
      # answer: the last reading is the most recent thing anybody knew.
      return if reading.nil?

      reading = blended(reading, landed) if acted
      skip    = skipped(reading, acted, landed, unprompted: unprompted)
      face    = ::Familiar::Faces.pick(conversation.familiar_theme, reading, skip: skip)
      return if face.nil? || !worth_changing?(conversation, face, reading, skip)

      ::Familiar::ExpressionState.set(conversation, face)
    end

    def readable?(conversation)
      return false if conversation.nil?

      conversation.mode.to_s == "familiar"
    end

    # A different face, and enough better to be worth the change.
    def worth_changing?(conversation, face, reading, skip)
      current = conversation.familiar_expression.to_s
      # Which pet, so the margin measures this pet's copy of the face it is
      # wearing - see Familiar::Faces::INDEX.
      theme   = conversation.familiar_theme
      return false if current == face.to_s

      # Nothing to hold on to: no face, or one with no profile to measure.
      return true if current.blank?
      return true if ::Familiar::Faces.profile(current, theme).nil?
      # `skip` is a face the pet must NOT be wearing, so holding on to it is not
      # one of the options and the margin doesn't get a vote. Without this the
      # two rules cancelled: "an action never leaves the pet resting" picked
      # `neutral_blush` over `neutral`, and the margin - correctly, on the
      # numbers alone - said the change wasn't worth making, so the pet rested
      # after every small favour exactly as before.
      return true if skip.map(&:to_s).include?(current)

      here  = ::Familiar::Faces.distance(::Familiar::Faces.profile(current, theme), reading)
      there = ::Familiar::Faces.distance(::Familiar::Faces.profile(face, theme), reading)
      here - there > STICKY_MARGIN
    end

    # ---- the transcript -----------------------------------------------------

    # Both sides. `readable` is inbound-only because it answers "what is there
    # left to look at", and what the PERSON said is the larger half of what
    # this is trying to measure.
    # Appended to the transcript of a turn nobody started.
    #
    # `transcript_for` drops hidden rows, so a self-initiated turn reaches the
    # reading as companion lines with no person in them — and the PROMPT tells
    # it to weight "the last thing they said", which on such a turn does not
    # exist. Without this the model falls back on the whole stretch, which for
    # a run of notifications reads as a long bad day rather than one small
    # piece of news.
    #
    # A sentence rather than a flag because the reading is a model call over
    # plain text; this is a fact about the transcript being read.
    UNPROMPTED_NOTE = "(Nobody said anything. The last line is news the companion " \
                      "delivered on its own, and they may not have seen it yet.)".freeze

    def transcript_for(conversation, unprompted: false)
      rows = conversation.messages.where(
        state: ::Message::SETTLED_STATES,
      ).where(
        "messages.metadata ->> 'kind' IS NULL OR messages.metadata ->> 'kind' NOT IN (?)",
        ::Message::SILENT_KINDS,
      ).where(
        "messages.metadata ->> 'hidden' IS DISTINCT FROM 'true'",
      ).recent.limit(WINDOW).to_a.reverse

      lines = within_one_exchange(rows).filter_map { |message| line_for(message) }
      return "" if lines.empty?

      lines.push(UNPROMPTED_NOTE) if unprompted
      lines.join("\n")
    end

    # Everything since the last long silence. Counts back from the newest and
    # stops at the first gap, so what is left is one stretch of talking rather
    # than however many rows WINDOW happened to reach - see EXCHANGE_GAP.
    #
    # The newest row is always kept, so this can never empty the transcript:
    # the question is what that row belongs WITH, and the answer is allowed to
    # be nothing.
    def within_one_exchange(rows)
      kept = []
      rows.reverse_each { |row|
        break if kept.last && (kept.last.created_at - row.created_at) > EXCHANGE_GAP

        kept << row
      }
      kept.reverse
    end

    def line_for(message)
      body = message.body.to_s.gsub(/\[\[[^\]]*\]\]/, "").squish
      return nil if body.blank?

      who = message.direction.to_s == "outbound" ? "Them" : "Companion"
      "#{who}: #{body.truncate(MAX_CHARS)}"
    end

    # ---- the answer ---------------------------------------------------------

    def parse(text)
      json = text.to_s[/\{.*\}/m]
      return nil if json.nil?

      parsed = ::JSON.parse(json)
      reading = ::Familiar::Faces::AXES.index_with { |axis| clamp(parsed[axis.to_s]) }
      # A reply that carried none of the four is a reply about something else.
      return nil if ::Familiar::Faces::AXES.none? { |axis| parsed.key?(axis.to_s) }

      reading
    rescue ::JSON::ParserError
      nil
    end

    # A turn that DID something for them and managed it never leaves the pet on
    # its resting face - that was the whole point of the reaction this replaced,
    # and it is a rule about the pet rather than a reading of the room, so it
    # belongs here and not in the numbers. Nothing is skipped on a turn that
    # only talked: a flat conversation is allowed to look flat.
    #
    # The same turn also puts away the faces that are not what a finished
    # errand looks like - see Familiar::Faces::NOT_A_CONFIRMATION.
    def skipped(reading, acted, landed, unprompted: false)
      skip = acted && landed ? [::Familiar::Faces.default] + ::Familiar::Faces::NOT_A_CONFIRMATION : []
      skip += ::Familiar::Faces::IRRITATED if theirs_to_carry?(reading)
      # Nobody said anything, so there is nobody for the pet to be fond of.
      skip += ::Familiar::Faces::TENDER if unprompted
      skip
    end

    # Low warmth and real weight: whatever is wrong, it is wrong FOR THEM and it
    # matters. That is the one reading a cross face must never answer - see
    # Familiar::Faces::IRRITATED.
    #
    # Both halves are needed and the weight half is what makes this a rule
    # rather than a mute button. Being briefly fed up with a companion that
    # can't find a light switch is low warmth too, and there a scowl is the
    # honest face; what separates them is whether anything is actually at stake.
    # The bar sits just above where a stalled errand lands so that case keeps
    # its face.
    CARRYING = { warmth: 0.35, weight: 0.45 }.freeze

    def theirs_to_carry?(reading)
      reading[:warmth].to_f <= CARRYING[:warmth] && reading[:weight].to_f >= CARRYING[:weight]
    end

    # strain is friction in THIS exchange, and on a turn nobody started there is
    # no exchange to have any in. The PROMPT says exactly that and the reading
    # came back with strain in it anyway, which is the shape of every rule here
    # that lost as prose. A definition the caller can enforce is not left to the
    # model: byte's `annoyed` sits at strain 0.80 and nothing else in its set is
    # within reach of it, so this is the whole difference between a briefing
    # that looks cross and one that doesn't.
    def unexchanged(reading)
      reading.nil? ? nil : reading.merge(strain: 0.0)
    end

    def blended(reading, landed)
      point, pull = landed ? [ACTED_POINT, ACTED_PULL] : [MISSED_POINT, MISSED_PULL]

      reading.to_h { |axis, value|
        toward = pull[axis].to_f
        [axis, clamp((value * (1 - toward)) + (point[axis].to_f * toward))]
      }
    end

    def clamp(value)
      value.to_f.clamp(0.0, 1.0)
    end

    def record_usage(result, conversation)
      ::FamiliarUsage.record!(result, user: conversation.user, kind: :sentiment, conversation: conversation)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::Sentiment] usage record failed: #{e.class}: #{e.message}")
    end
  end
end
