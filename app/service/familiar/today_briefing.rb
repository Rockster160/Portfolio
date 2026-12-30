module Familiar
  # The "Today" briefing seed + delivery. Fired by the daily reminder carrying
  # the `today_briefing` talent (Familiar::TodaySchedule), and by hand with the
  # `/today` slash command (FamiliarController#send_today_briefing). The hero chip
  # that used to run one is long gone; comments here said otherwise for a while
  # and sent people looking for a button that isn't there.
  #
  # A turn answering the seed is offered NO TOOLS — see Familiar::Oracle::Turn#tools.
  # It has its whole day already and nothing it called could reach anybody, and
  # left with `today_briefing` it sent itself another seed, forever.
  #
  # The SCHEDULE is a morning thing. The briefing is not — the chip is there all
  # day and gets tapped at all hours, so nothing in the seed may assume which
  # part of the day it's being read in. Anything that needs the hour reads it
  # off the clock (Familiar::Day) or off `Part of day` at the top of the prompt.
  module TodayBriefing
    module_function

    # No sample sentences, no record names, no quoted phrasing to avoid.
    #
    # And no REGISTER, either. This block is the last thing in the seed and it
    # says so out loud, which puts it above the persona and the tone profile on
    # the one question those two exist to answer. Every pet gets this prompt, so
    # a dial set here ("warmer than bouncy", "go warmer") is one companion's
    # calibration handed to all of them, and it outranks the file the voice
    # actually lives in - rewrite a persona and the briefing comes out
    # unchanged, because the briefing was never reading it. What belongs here is
    # the SHAPE of a Today: what reaches them, how long it runs, prose not
    # structure. How it sounds belongs to whoever is saying it.
    #
    # Every concrete example that has ever been in here came back out in a
    # briefing. Two agenda items were named in this prompt purely as
    # what-not-to-say illustrations, and both were then read out by name on the
    # days they came round. The same happened with the wry asides listed as
    # padding: banning a phrase by quoting it is still handing over a phrase.
    # The rules below describe SHAPES, and nothing in them can be echoed.
    TONE = <<~TONE.strip.freeze
      LAST AND MOST IMPORTANT: this is you talking. Everything above is WHAT to say; this is how it should sound, and a briefing with every fact right and no voice in it has still failed.

      Write it the way you'd catch a friend up on their day, glad to be the one doing it. Open like a person, take the natural phrasing over the clinical one, and where something genuinely earns a reaction, give it one - real interest in a good day is what tells them a friend read this and not a script. The register is yours, and it is the one in your persona and your tone profile - how warm you run, how loud, which words are yours, what your punctuation does. Nothing in this request moves any of that. A Today is you catching them up, not a house voice every companion writes in.

      Make every clause carry something. The test is subtraction, applied to each one you write: cut it, and if they still know everything they knew before, it was decoration. One good observation in a message is yours to keep; one attached to each item in turn is a tic, and it's the loudest way this stops sounding like you. The greeting is exempt - it carries no information by design, and a briefing that opens cold is the failure the rest of this is trying to avoid.

      Put warmth at the FRONT of a line, as a reaction to the thing itself. It has to be audible that you like them, in whatever way your own voice does that.

      Just say the thing, and let the message move from one beat to the next on its own. What joins two beats comes out of what the day is, so no two briefings ever join up the same way.

      Tight, not truncated. Every line earns its place, none of them run long, and the message is however many lines the day actually has in it. Break it into short paragraphs with a blank line between distinct beats so it renders clean and skimmable. Prose the whole way down - no headings, no sections, no bullets. Structure is what turns a message into a document about their day, and a day is not a document. **Bold** is fine and welcome where it lands on the thing that actually matters; what it must not become is every name and every time in turn, which puts the weight on whichever words a formatter would reach for and reads as markup rather than emphasis.

      Commas and short sentences carry the rhythm; keep em dashes out of it.

      An emoji, if you use one, has to be ABOUT something in the message: warmth you actually feel, or a reaction to one specific thing. If it could move to a different day's briefing unchanged, leave it out.
    TONE

    # A Today ALWAYS opens with a hello. There is no branch here and there
    # should never be one again.
    #
    # It started as four paragraphs of "OPEN with a warm greeting WHEN IT FITS",
    # and four of seven briefings over two days either skipped it or landed it
    # flat. The judgement then moved here, where the timestamps are — greet
    # unless they'd spoken in the last 30 minutes — which was still a branch,
    # just a better-informed one, and it was answering the wrong question.
    # Whether a hello fits isn't a fact about how recently anyone spoke: a Today
    # is a THING WITH A SHAPE, and the shape opens with a hello, whether it was
    # asked for at 8am, a second time at noon, or in the middle of a
    # conversation. Two in a row is not a bug.
    #
    # What reaches the model is an instruction with nothing left to weigh.

    # The exact directive, so Familiar::Oracle::Turn can tell that the seed really did
    # ask for one before putting a hello on a reply that lacks it.
    GREET_DIRECTIVE = "OPEN WITH A GREETING.".freeze

    # The news of a clear day, in the seed's own words rather than as a fact.
    # Familiar::UnpromptedLore reads it back, since the facts never carry it.
    DAY_IS_CLEAR = "Their day is clear: nothing on it, nothing due, nothing waiting.".freeze

    # A day with nothing in it leaves the model a message to fill and only the
    # thread to fill it from, so this says where the message ends. The words
    # around it are still the model's own.
    EMPTY_DAY = "#{DAY_IS_CLEAR} That is the whole of today's news. After the hello, say " \
                "the day is theirs in a line of your own and stop there. What was said " \
                "earlier in this conversation belongs to the conversation, so none of it " \
                "goes into today.".freeze

    # The same clear day, for a briefing that still has their own section to
    # carry: the day is theirs, and what they asked for comes after it.
    CLEAR_DAY = "#{DAY_IS_CLEAR} Say the day is theirs in a line of your own.".freeze

    # Their own lines go under this, where they wrote them among the parts
    # (Familiar::BriefingPrefs).
    CUSTOM_HEADING = "THEY ALSO ASKED FOR".freeze

    def greeting_ordered?(seed_body)
      seed_body.to_s.include?(GREET_DIRECTIVE)
    end

    # Which set of hellos fits the clock, for the fallback in Familiar::Oracle::Turn
    # when the model didn't write one of its own. Keyed off the same
    # `part_of_day` the prompt is built from, so the two can't disagree about
    # what half of the day it is.
    #
    # Late night gets its own set rather than borrowing evening's: the prompt
    # tells the model to drop the time-of-day framing after hours, and wishing
    # somebody a good evening at 2am is the exact tell it's trying to avoid.
    GREETING_KINDS = {
      "morning"    => :greeting_morning,
      "afternoon"  => :greeting_afternoon,
      "evening"    => :greeting_evening,
      "late night" => :greeting_late_night,
    }.freeze

    def greeting_kind(user)
      zone = ActiveSupport::TimeZone[user&.timezone.to_s] || Time.zone
      part = Familiar::Personality.part_of_day(Time.current.in_time_zone(zone))
      GREETING_KINDS.fetch(part, :greeting_morning)
    end

    # The weather half of the same idea as GREET_DIRECTIVE: the exact wording, so
    # Familiar::Oracle::Turn can tell the seed really did carry a forecast before
    # deciding a briefing came back without one. Absent whenever `weather_block`
    # is empty, which is what keeps the repair off a late-in-the-day briefing
    # that was never given figures.
    WEATHER_DIRECTIVE = "THE HIGH AND THE LOW GO IN, in one short line.".freeze

    def weather_ordered?(seed_body)
      seed_body.to_s.include?(WEATHER_DIRECTIVE)
    end

    # The line, composed here rather than asked for.
    #
    # This is the third attempt and the first one that isn't a request. It went
    # in as "Give me the high and the low, in one short line", was rewritten to
    # THE HIGH AND THE LOW GO IN when that got dropped three briefings running,
    # and gained a pre-send readback naming it - and the three briefings after
    # that all carried the strongest wording yet and all went out with no
    # weather in them, eight running. The readback is being READ: its other two
    # checks held every time over those same three. It is this one line that
    # keeps losing, so it stops being a line the model has to remember to write.
    #
    # Same trade as with_greeting, and the same limit: this only fills a
    # silence. Whenever the model writes its own the model's is what ships,
    # because it can put the figures in a sentence that belongs to the rest of
    # the message and this can only put them on the end.
    # A percentage only when there is one to give. `day_notable` labels a day off
    # the forecast's `main` as well as its `pop`, so "Rain" with a chance that
    # rounds to zero is a real state and "a 0% chance of rain" is a sentence
    # arguing with itself. The label is still worth saying; the number is what
    # has to go.
    NOTABLE_CLAUSES = {
      "rain"   => ->(pop) { pop.positive? ? "a #{pop}% chance of rain" : "a bit of rain around" },
      "storms" => ->(pop) { pop.positive? ? "storms around, #{pop}% chance" : "storms around" },
      "snow"   => ->(pop) { pop.positive? ? "snow, #{pop}% chance" : "snow around" },
      "windy"  => ->(_pop) { "wind worth knowing about" },
    }.freeze

    def weather_line(figures)
      figures = figures.to_h.symbolize_keys
      high    = figures[:high]
      low     = figures[:low]
      return nil if high.nil? || low.nil?

      clause = NOTABLE_CLAUSES[figures[:notable].to_s]&.call(figures[:rain].to_i)
      "High of #{high}°F today, low of #{low}°F#{", with #{clause}" if clause}."
    end

    # The week's flagged days, composed here for the same reason the line above
    # it is - and it is the same rule, losing the same way.
    #
    # Every seed can carry "This week to flag: rain Thu, Fri, Sat & Sun. Give a
    # short heads-up for any day with rain / wind / snow", with one of them
    # additionally carrying a whole Alpine block reading 99%, 100%, 100%, and
    # all THREE briefings go out with no mention of any of it. All three also
    # ended on the identical `weather_line` string, which is the tell: none of
    # the models wrote weather at all, the fallback filled today's figures, and
    # the week half had no fallback to fill it.
    #
    # Same trade as weather_line, again: this only fills a silence.
    def week_line(outlook)
      outlook = outlook.to_s.strip
      return nil if outlook.blank?

      said = expand_days(outlook)
      "#{said[0].upcase}#{said[1..]} this week."
    end

    # Taken from the formatter rather than hand-kept, so the abbreviations this
    # knows are exactly the ones `strftime("%a")` produces.
    DAY_NAMES   = ::Date::ABBR_DAYNAMES.zip(::Date::DAYNAMES).to_h.freeze
    DAY_ABBREVS = DAY_NAMES.keys.freeze
    DAY_WORDS   = (::Date::DAYNAMES + DAY_ABBREVS).freeze

    # "Sunday through Thursday", "Mon-Fri", "Tue to Thu". Wrapping past Saturday
    # is handled by the caller, so "Friday through Tuesday" is five days and not
    # a mistake.
    DAY_RANGE_RX = /
      \b(#{DAY_WORDS.join("|")})\b \s* (?:through|thru|to|until|till|[-\u2013\u2014]) \s* \b(#{DAY_WORDS.join("|")})\b
    /xi

    # `week_outlook` writes days as `%a` because it is compact SEED input, and
    # this is the one place that string becomes prose. "Rain Mon this week." is
    # not a sentence anybody writes - the briefings that wrote their own week off
    # the same forecast both spelled the day out.
    #
    # Expanded here rather than at the source so the seed stays compact, and
    # safely, because `flagged_days` and `week_said?` both read the raw outlook
    # before this runs (see Familiar::Oracle::Turn#with_week_weather).
    def expand_days(outlook)
      outlook.gsub(/\b(#{DAY_ABBREVS.join("|")})\b/) { DAY_NAMES[::Regexp.last_match(1)] }
    end

    # The days `week_outlook` flagged, as the abbreviations it wrote them in.
    def flagged_days(outlook)
      outlook.to_s.scan(/\b(#{DAY_ABBREVS.join("|")})\b/).flatten.uniq
    end

    # The words that make a day word a WEATHER mention rather than a date.
    WEATHER_WORDS_RX = /
      \b(?: rain|rainy|rains|shower|showers|wet|drizzle|downpour|
            storm|storms|stormy|thunder|lightning|
            snow|snowy|snowing|sleet|hail|
            wind|winds|windy|gust|gusts|gusty|breezy|
            sunny|forecast|weather|degrees )\b
    /xi

    # Did the briefing already say one of them?
    #
    # Generous inside a sentence, in the same direction weather_missing? is: a
    # flagged day named in ANY of the ways a person writes one suppresses the
    # repair, because a second heads-up under one the model wrote itself reads
    # worse than a rare miss. "tomorrow" is in the list because the prompt asks
    # for that word rather than the weekday name for the next day out, so a
    # correct briefing is one that never writes the abbreviation at all.
    #
    # But the day word has to be doing WEATHER work. Matched against the whole
    # body it wasn't: "Dinner on Monday at 6:30 PM" and "Monday's got dinner
    # out too" both satisfy it when Monday is a flagged day, and the briefings
    # then go out with no forecast at all on a day carrying rain four days
    # running. Other briefings lose the line the same way
    # the morning before, on "a little art show tomorrow evening". An agenda
    # item on a rainy day is the ordinary case, not the rare one - the days
    # worth flagging and the days with plans are drawn from the same week.
    #
    # So the day word and a weather word have to be in the same sentence. The
    # cost is the mirror of the old one: a heads-up phrased around a word not on
    # the list ("Monday looks grim") earns a second line. That trade goes this
    # way because a duplicate is visible and a silence isn't.
    #
    # And the sentence has to be about the right PLACE. A seed saying "This
    # week: rain Wed & Thu, windy Sun" gets none of it said, because the
    # briefing wrote "Alpine looks rainy tomorrow from 8:00 AM to 1:00 PM, and
    # the rest of the week there's rain odds on Monday, Wednesday, Thursday, and
    # Friday" - one sentence about a canyon, carrying a weather word and every
    # flagged day, and the repair stands down. A briefing built from an
    # identical WEATHER block and no ALPINE one says the week's line fine. The
    # Alpine block is gated to one person
    # (Familiar::BriefingFacts.alpine?), so this loses on exactly the briefing
    # nobody has a second copy of.
    # EVERY flagged day, not any one of them.
    #
    # `any?` was a deliberate trade and the paragraph above says why - a second
    # heads-up under one the model wrote itself reads worse than a rare miss.
    # The evidence against it: a seed flagging rain Wed, Thu and Fri gets
    # "Thursday's rain is sitting at 79%, and Friday's is at 98%", which
    # satisfies the check for Wednesday as well, and Wednesday is never said.
    # The other companions say "Wed, Thu, and Fri" off an
    # identical WEATHER block.
    #
    # The miss turned out not to be rare - it fires whenever the model writes
    # two days out of three, which is an ordinary thing for it to do. So the
    # trade now costs what it was always meant to cost, a duplicate line in the
    # case where two of three were written, and buys back the day that was
    # dropped. A duplicate is visible and a silence isn't; that was the
    # argument for the original trade and it points the other way here.
    #
    # Per DAY rather than per word: `day_words` returns the aliases for each
    # flagged day flattened together, and requiring all of THOSE would demand
    # both "Wed" and "Wednesday" in the same briefing.
    def week_said?(body, days, today: Date.current)
      return true if body.blank? || days.empty?

      said = home_sentences(body).grep(WEATHER_WORDS_RX)
      said = said.map { |sentence| with_day_ranges_filled(sentence) }
      return false if said.empty?

      day_word_groups(days, today).all? { |names|
        names.any? { |word| said.any? { |sentence| sentence.match?(/\b#{Regexp.escape(word)}\b/i) } }
      }
    end

    # The canyon by either of the names the seed and the glossary give it -
    # "Alpine" the place, "Horsetail" the trailhead they actually drive to.
    ALPINE_PLACE_RX = /\b(?:alpine|horsetail)\b/i

    # What each sentence says about the weather where they LIVE - up to the point
    # it turns to the canyon, if it does.
    #
    # Naming the canyon used to throw the whole sentence away, and a briefing that
    # mentions both in one breath is an ordinary thing to write: "This week's got
    # rain on Monday and Tuesday, and Alpine's following that same beat" said the
    # home week perfectly, lost its sentence to the word Alpine, and got the week
    # stapled underneath it saying the same thing over again.
    #
    # The comment that stood here called that duplicate the cheaper error, and
    # against a silence it is - but it is not a trade worth making when the home
    # half of the sentence is sitting right there in front of the comma.
    def home_sentences(body)
      sentences(body).filter_map { |sentence| home_half(sentence) }
    end

    # The sentence, or the clause it opens with when the canyon comes later.
    #
    # Cut at the CLAUSE boundary rather than at the word, because "Rain Thu and
    # Fri up Alpine" would otherwise hand back "Rain Thu and Fri up" and count a
    # canyon forecast as the home one. With no boundary in front of it the canyon
    # owns the sentence, which is the 12 Sep miss this whole check exists for:
    # "Alpine looks rainy tomorrow..., and the rest of the week there's rain odds
    # on Monday, Thu, and Fri" is all one forecast, and it is not theirs.
    def home_half(sentence)
      canyon = sentence =~ ALPINE_PLACE_RX
      return sentence if canyon.nil?

      at = connector_before(sentence, canyon)
      return nil if at.nil?

      sentence[0...at].strip.presence
    end

    # A claim that the week is quiet, on a week that isn't.
    #
    # The week staple can fire on all three morning briefings and on two of them
    # land directly under a sentence saying the opposite:
    # "the week looks pretty clear overall, so nothing spicy lurking out
    # there" / "Rain Sun & Mon this week." Or "The week ahead looks mostly
    # steady from here, so nothing is shouting for attention just yet!" / the
    # same line. Appending left both standing, so the briefing said two opposite
    # things about the same week.
    #
    # The append was never the whole problem. `week_outlook` had already flagged
    # the days, so a sentence calling the week clear is a FALSE FACT whether or
    # not anything follows it, and this is `with_corrected_temperatures` for the
    # week: the wrong claim comes out in place, the same way a wrong high does.
    #
    # It only ever runs on a briefing whose week Familiar::Oracle::Turn has already
    # judged unsaid, which means the model's account of the week is known to be
    # wrong before a word is cut.
    CALM_RX = /\b(?:clear|clears|calm|steady|quiet|mild|mellow|uneventful|settled|unremarkable|nothing|none)\b/i
    WEEK_WORD_RX = /\bweek\b/i

    # Where a clause about the week hangs off the sentence in front of it. The
    # figures usually live in that first half - 5456 carried the high and the
    # low there - so cutting the sentence whole would take real facts with it.
    CONNECTOR_RX = /,\s+(?:and|but|so|though|although|while|with)\s+/i

    SENTENCE_RX = /[^.!?\n]+[.!?]*/

    def without_calm_week(body, days=[])
      text = body.to_s
      return text if text.blank?

      words = day_words(days, Date.current)
      out   = text.gsub(SENTENCE_RX) { |sentence|
        next sentence unless calm_week_claim?(sentence, words)

        cut_week_claim(sentence)
      }
      out = out.gsub(/[ \t]+/, " ").gsub(/ *\n */, "\n").gsub(/\n{3,}/, "\n\n").strip
      out.match?(/[[:alpha:]]/) ? out : text
    end

    # A day the flagged list names is the model doing the job, however flatly it
    # reads, and nothing here gets to touch it.
    def calm_week_claim?(sentence, words)
      sentence.match?(WEEK_WORD_RX) && sentence.match?(CALM_RX) &&
        words.none? { |word| sentence.match?(/\b#{Regexp.escape(word)}\b/i) }
    end

    # From the connector in front of the week to the end of the sentence, or the
    # whole sentence when the week is what it opens on.
    def cut_week_claim(sentence)
      head, tail = split_at_week_connector(sentence)
      return "" if head.blank?

      return sentence if tail.match?(CALM_RX) == false

      "#{head.rstrip}#{sentence[/[.!?]+\z/] || "."}"
    end

    def split_at_week_connector(sentence)
      week = sentence =~ WEEK_WORD_RX
      return [nil, sentence] if week.nil?

      at = connector_before(sentence, week)
      return [nil, sentence] if at.nil?

      [sentence[0...at], sentence[at..]]
    end

    # Where the LAST clause boundary before `index` begins, or nil if the
    # sentence has none in front of it. Both callers want the same thing - the
    # part of the sentence that comes before the turn it takes - and the last one
    # rather than the first, so "High 79, low 52, and this week..." cuts at the
    # week rather than at the low.
    def connector_before(sentence, index)
      cut = nil
      sentence.enum_for(:scan, CONNECTOR_RX).each { cut = Regexp.last_match if Regexp.last_match.begin(0) < index }
      cut&.begin(0)
    end

    # Sentences, and also lines: a briefing is half prose and half bullets, and
    # a bullet ending without punctuation is one sentence's worth of claim.
    def sentences(body)
      body.to_s.split(/\n+|(?<=[.!?])\s+/).map(&:strip).compact_blank
    end

    def day_words(days, today) = day_word_groups(days, today).flatten.uniq

    # A range NAMES its two ends and MEANS every day between them. The per-day
    # check only reads names, so "the week stays soaked: rain Sunday through
    # Thursday" counted as two days out of five and the week line got stapled on
    # underneath a sentence that had already said it - three mornings running,
    # on two different companions. `week_dropped?` reads the same check, so the
    # draft also burned a corrective round being told the week was missing.
    #
    # The run is APPENDED rather than substituted in. Every reader of these
    # sentences matches whole words, so the names only have to be present; and
    # leaving the range where it was keeps the sentence the model actually wrote
    # legible to anything that logs it.
    def with_day_ranges_filled(sentence)
      sentence.gsub(DAY_RANGE_RX) { |range|
        from = day_index(::Regexp.last_match(1))
        to   = day_index(::Regexp.last_match(2))
        next range if from.nil? || to.nil?

        span = (0..((to - from) % 7)).map { |step| ::Date::DAYNAMES[(from + step) % 7] }
        "#{range} #{span.join(" ")}"
      }
    end

    def day_index(word) = ::Date::DAYNAMES.index(DAY_NAMES[word.capitalize] || word.capitalize)

    # One group per flagged day: every way that day could have been named.
    # `week_said?` needs them kept apart, and everything else wants them flat.
    def day_word_groups(days, today)
      days.map { |abbrev|
        full = DAY_NAMES[abbrev]
        # Only `flagged_days` feeds this, and it can only return an abbreviation
        # this knows. Anything else is the abbreviation and nothing derived from
        # it, rather than a weekday picked by an index that fell through to 0.
        next [abbrev] if full.nil?

        wday  = Date::DAYNAMES.index(full).to_i
        names = [abbrev, full]
        names << "tomorrow" if today.tomorrow.wday == wday
        names << "weekend" if [0, 6].include?(wday)
        names
      }
    end

    # Today's Alpine rain hours, composed here for the third time this rule has
    # needed composing.
    #
    # `weather_line` covers today's figures and `week_line` covers the week's
    # day names; the HOURS were the one piece of the weather rule with nothing
    # behind them, and they are the piece the seed asks for most directly -
    # "Rain windows today (give these times)". Dropped by all three briefings
    # on one morning, and dropped again the next by the briefing that got both
    # of the other two fallbacks right - which is what says it isn't a phrasing
    # problem.
    #
    # Same trade as the two above: this only fills a silence.
    def rain_hours_line(windows)
      windows = Array(windows).compact_blank
      return nil if windows.empty?

      "Rain in Alpine #{windows.to_sentence}."
    end

    # The start of a window as `PlungeAdvisor.format_window` writes one:
    # "8pm-9pm", "11pm-12am", and since Familiar::Clock.range started saying a
    # shared meridiem once, "3-6pm".
    #
    # The meridiem on the start is OPTIONAL, and borrowed from the end when it
    # isn't there. A seed carrying "Rain in Alpine 3-6pm" against a briefing
    # with no hours repairs nothing if this requires a meridiem straight after
    # the start hour: it matches nothing in "3-6pm", and an empty list of starts
    # reads as "already said". That leaves every window inside one half of the
    # day unrepairable.
    RAIN_WINDOW_RX = /\A(?<hour>\d{1,2})(?::\d{2})?(?<mer>am|pm)?(?:-\d{1,2}(?::\d{2})?(?<end>am|pm))?/i

    # Today's rain windows the briefing didn't give.
    #
    # Per window rather than `any?`. That is the third time this trade has come
    # up in this file and the third time it has gone this way - `week_said?` and
    # `week_odds_missing` both started as `any?` and both were reversed on the
    # same discovery. The comment that stood here defended it as "a second set of
    # hours under ones the model wrote itself reads worse than a rare miss", and
    # the miss turned out not to be rare: a seed carrying four windows got three
    # back, and the sentence ran straight from midnight to the following
    # afternoon, so nothing in it read as absent.
    #
    # Restoring only what went missing is what makes the trade unnecessary in the
    # first place - the line reads "Rain in Alpine 2-3am." rather than reciting
    # all four back.
    #
    # Only the START of each window is looked for: "rain from 6 tonight" is the
    # sentence the rule wanted and it never names the end.
    def rain_hours_missing(body, windows)
      return [] if body.blank?

      said = weather_sentences(body)
      Array(windows).compact_blank.reject { |window|
        start = window_starts([window]).first
        # No meridiem anywhere in the window leaves nothing to search for, and a
        # window nobody can look for is not one to staple back on.
        start.nil? || window_said?(said, start)
      }
    end

    # Only the sentences that are ABOUT the weather.
    #
    # A clock time anywhere else in a briefing is not evidence that a forecast
    # was given, and that is exactly the miss: "Thursday has your iCapital
    # interview at 10am" suppressed a 10am-3pm rain window, because an unrelated
    # agenda item happened to fall on the same o'clock. The 7-9am window beside
    # it survived only because nothing else that morning was at 7.
    #
    # `week_said?` has narrowed this way since it was written, for the same
    # reason. Narrowing to the sentences naming ALPINE was the other candidate
    # and is the wrong one: the model writes today's canyon hours without naming
    # the canyon at all ("rain off and on from 11am to 3pm"), so a place test
    # would read every window as dropped and staple all of them back.
    def weather_sentences(body)
      sentences(body).grep(WEATHER_WORDS_RX).join(" ")
    end

    def window_starts(windows)
      Array(windows).filter_map { |w| RAIN_WINDOW_RX.match(w.to_s) }.select { |m| m[:mer] || m[:end] }
    end

    # "3pm", "3 p.m.", "3:00pm" - or the start of a range the briefing wrote
    # the same way the seed does, "3-6pm" or "3 to 6pm", where the start hour
    # carries no meridiem of its own.
    def window_said?(body, start)
      mer = (start[:mer] || start[:end]).downcase.chars.join("\\.?")
      body.match?(/(?<!\d)#{start[:hour]}\s*(?::\d{2})?\s*(?:#{mer}\.?|(?:-|\u2013|to)\s*\d)/i)
    end

    # Ages as Lore#waiting_label writes them: "today", "since yesterday",
    # "N days" up to 13, "N weeks" beyond that.
    AGE_RX = /\A(?<count>\d+)\s+(?<unit>day|week)s?\z/i

    # Spelled out, because a briefing writes prose rather than a field. Moss got
    # seven weeks right as "seven weeks is a long time to carry that one!", and a
    # digit-only test would have called that a drop and nudged a correct
    # briefing. Only as far as the labels reach.
    AGE_WORDS = %w[
      zero one two three four five six seven eight nine ten eleven twelve thirteen
    ].freeze

    # Did the float say how long the thought has been sitting there?
    #
    # The rule asks for the age in the same breath as the thought, and gives the
    # reason in its own sentence: "A thought from a fortnight ago, renamed and
    # read back without its age, arrives as a job somebody set them this
    # morning." That is not a preference about style. A three-week-old note came
    # back as "the little one to keep an eye on today... maybe a good day to chip
    # away at them a bit", which is a task somebody was set this morning.
    #
    # Six losses across two windows, four of them on days the thought itself came
    # through perfectly - so the thought is not what needs restoring, the bracket
    # is. Only ever asked when the thought WAS named: see Familiar::StashClaim.named?.
    def stash_age_said?(body, idea)
      waiting = (idea.is_a?(::Hash) ? idea[:waiting] : nil).to_s
      return true if waiting.blank? || body.blank?

      age = AGE_RX.match(waiting)
      # "today" and "since yesterday" carry no figure, so the words ARE the age.
      return body.to_s.match?(/\b#{Regexp.escape(waiting)}\b/i) if age.nil?

      forms = [age[:count], AGE_WORDS[age[:count].to_i]].compact_blank
      body.to_s.match?(/\b(?:#{forms.map { |f| Regexp.escape(f) }.join("|")})[\s-]*#{age[:unit]}s?\b/i)
    end

    # A day in Alpine's WEEK, as PlungeAdvisor.loose_rain writes one:
    # "Monday, rain at 27% - the forecast has no hours that far out, so the day
    # on its own is the whole of it". Its timed siblings carry no figure and are
    # ALPINE_HOURS_RX's.
    ALPINE_ODDS_RX = /\A(?<day>[A-Za-z]+),\s*(?<kind>[a-z]+)\s+at\s+(?<pop>\d{1,3})%/i

    # A timed day in Alpine's week, as PlungeAdvisor.timed_rain writes one:
    # "tomorrow, rain 1-7pm", "Thursday, rain 8am-1pm". The weather word is
    # REQUIRED, and it is required in the seed for the reason `timed_rain`
    # gives. Still disjoint from ALPINE_ODDS_RX, which needs an "at N%" the
    # window pattern cannot swallow.
    #
    # These were said to be `rain_hours_line`'s business, and it only ever takes
    # TODAY's windows, so nothing restored them at all - morning after morning
    # the seed carried tomorrow's Alpine hours and the briefing went out without
    # them.
    ALPINE_HOURS_RX = /
      \A(?<day>[A-Za-z]+),\s*rain\s+
      (?<window>\d{1,2}(?::\d{2})?(?:am|pm)?(?:-\d{1,2}(?::\d{2})?(?:am|pm))?)
      \s*\z
    /xi

    def alpine_week_odds(lines)
      Array(lines).filter_map { |line| ALPINE_ODDS_RX.match(line.to_s) }
    end

    # The timed Alpine days whose hours the briefing didn't give. Per day, for
    # the reason `week_odds_missing` gives, and against the weather sentences
    # only, for the reason `weather_sentences` gives - this is the check the
    # iCapital collision was found on.
    def week_hours_missing(body, lines)
      return [] if body.blank?

      said = weather_sentences(body)
      Array(lines).filter_map { |line| ALPINE_HOURS_RX.match(line.to_s) }.select { |m|
        start = window_starts([m[:window]]).first
        start && !window_said?(said, start)
      }
    end

    # The Alpine days whose ODDS the briefing didn't give.
    #
    # A seed listing Monday 27%, Wednesday 30%, Thursday 100% and Friday 77%
    # gets back "the rest of the week there's rain odds on Monday, Wednesday,
    # Thursday, and Friday" - every day, not one number, against a seed that
    # says "Anything above an ordinary day
    # goes in with its odds". It then closed on "Monday at 3:40 PM is Plunge
    # with Wil at Horsetail Falls. Nice little canyon weather for that one",
    # which is Monday's 27% read as an all-clear. With the odds stripped a hedge
    # became an endorsement, and that is why this is worth a repair rather than
    # a wording change.
    #
    # Per day rather than `any?`, which is the opposite call from `week_said?`
    # and `week_said?` above. Those ask whether a SUBJECT was raised;
    # this one asks whether four specific figures are present, and three out of
    # four is the failure - the one that goes missing is as likely to be the
    # 100% as not.
    def week_odds_missing(body, lines)
      return [] if body.blank?

      alpine_week_odds(lines).reject { |m|
        body.match?(/(?<!\d)#{m[:pop]}\s*(?:%|percent)/i)
      }
    end

    # Only the ones that went missing, so a briefing that gave two of four
    # doesn't get both of them read back at it. The timed days first, because
    # they are the sooner ones.
    # The hours parts carry the KIND, because `PlungeAdvisor.timed_rain` only
    # ever writes rain windows into that list and a bare range does not say so.
    # "In Alpine, tomorrow 7-9am and Tuesday rain at 62%." puts a time range
    # with no subject next to a percentage, and it reads as an appointment.
    def week_odds_line(missing, hours=[])
      parts = Array(hours).map { |m| "rain #{m[:day]} #{m[:window]}" }
      parts += Array(missing).map { |m| "#{m[:day]} #{m[:kind].downcase} at #{m[:pop]}%" }
      return nil if parts.empty?

      "In Alpine, #{parts.to_sentence}."
    end

    # The missing odds written INTO the sentence that already named their day,
    # rather than appended as a second forecast.
    #
    # A day list with the figures taken out is a complete-looking sentence -
    # `week_odds_missing` says so - and what it is short of is one token. That is
    # `with_corrected_temperatures`'s shape rather than `week_line`'s: the
    # restoration belongs where the claim already is, because a briefing that
    # raised the subject and then carries a second paragraph raising it again is
    # the one thing every repair in the chain is written to avoid.
    #
    # Returns the body and the days it could NOT place. Those still append,
    # which is where a day the briefing never mentioned belongs.
    #
    # `avoid` is every day the HOME week flagged, and nothing on that list is
    # written in anywhere. A sentence naming a day both forecasts flagged is as
    # likely to be about home as about the canyon, and a canyon figure slotted
    # into a home sentence is a WRONG fact where a duplicated one used to be -
    # the one direction this file does not trade in.
    def with_week_odds_written_in(body, missing, avoid: [])
      text    = body.to_s
      skipped = day_words(avoid, Date.current).map(&:downcase)

      unplaced = Array(missing).reject { |m|
        next false if skipped.include?(m[:day].to_s.downcase)

        written = odds_written_in(text, m)
        next false if written.nil?

        text = written
        true
      }
      [text, unplaced]
    end

    # A figure already sitting against the day, which is another day's odds
    # read as this one's. Short-range, because what follows the day word in a
    # list is the next day along.
    ODDS_AT_HAND_RX = /\A[^.!?]{0,12}\d{1,3}\s*(?:%|percent)/i

    # One day's figure, into the first weather sentence that names it. nil when
    # there is no such sentence, so the caller can append instead.
    def odds_written_in(text, match)
      day = match[:day].to_s
      return nil if day.blank?

      day_rx   = /\b#{Regexp.escape(day)}\b/i
      sentence = sentences(text).grep(WEATHER_WORDS_RX).find { |s| s.match?(day_rx) }
      return nil if sentence.nil?

      ends = (sentence =~ day_rx) + day.length
      rest = sentence[ends..].to_s
      return nil if rest.match?(ODDS_AT_HAND_RX)

      text.sub(sentence, "#{sentence[0...ends]} (#{match[:pop]}%)#{rest}")
    end

    # The departure time, composed here for the same reason the weather line is.
    #
    # `leave_by` arrives already worked out and the prompt is explicit about it
    # - "Both are figures; say the figures" - and it keeps losing to the shape
    # that names the CATEGORY instead: "You've got Yoga first this morning,
    # with a pretty full drive time before it", sent at 8:25 to somebody who has
    # to walk out at 8:46, with neither figure in it. The travel
    # alert covered it eleven minutes later, which is the only reason nothing
    # broke; the briefing is the one that arrives while there is still time.
    #
    # Same trade as weather_line: this only fills a silence. When the model puts
    # the clock time in its own sentence, the model's is what ships.
    def leave_line(items)
      parts = Array(items).filter_map { |i|
        next if i[:leave_by].blank?

        drive = i[:drive_min].to_i
        "#{i[:title]}: leave by #{i[:leave_by]}#{", about #{drive} minutes' drive" if drive.positive?}"
      }
      return nil if parts.empty?

      "#{parts.join(". ")}."
    end
    # ---- the seed ----------------------------------------------------------
    #
    # Every piece of this prompt has to earn its place.
    #
    # The old one ran to about two thousand words, and most of it was about
    # WHICH facts to use: where to look, what had already been filtered, what to
    # leave out, what not to claim about the things it had left out. All of that
    # is decided in Familiar::BriefingFacts now, in Ruby, where it's testable and
    # the same every day. What's left here is how to SOUND, and every line of it
    # is a rule about writing rather than about choosing.
    #
    # Two consequences worth stating, because they're what makes the rest short:
    #
    # - Nothing has to be looked up, so the briefing turn is offered no
    #   `get_context` at all (Familiar::Oracle::Turn#tools). A model that can fetch
    #   twenty sections will read some of them out, whatever the prompt above
    #   them says.
    # - Rules are only in front of the model when the day has their subject in
    #   it. A paragraph about partners' calendars on a day with no partner item
    #   teaches it to go looking for one.
    #
    # Written POSITIVELY. "notes to write from, not lines to read out" was the
    # last anti-example standing: a rule phrased as the mistake still hands over
    # the mistake. Say the thing to do.

    # Rules whose subject can be absent from a day.
    WRITING_RULES = {
      # Their own answers, given minutes ago, so the figures are already known
      # to them and are only here to be understood.
      feeling:   "They checked in just before this, and HOW THEY ARE is what they told you. Let it set how you talk to them all the way through: gentle and steady on a hard morning, bright on a good one. Show you heard it in a line of your own, in words, the way a friend who'd read it would; the figures are yours to understand.",
      travel:    "A leave-by is a clock time to walk out of the door, with the drive and the get-there-early buffer already taken off. Say it in the same sentence that names the thing - it's the part they can act on without doing the arithmetic.",
      # No sample sentence here, and there must not be one. The names in this
      # house are real, and every illustration ever written into this prompt has
      # come back out of it on a day it didn't fit. The SHAPE is the rule: name
      # first, then what they have, then when.
      partner:   "A line whose title starts with a name is that person's. Say it as theirs, in that order - who, what, when - so it lands as news about somebody they care about. One clause is plenty, and their own day is what the message is about.",
      all_day:   "Something marked all day is simply ON today. Name it and say today; the clock has nothing to add to a date.",
      cancelled: "A cancelled thing is one of the most useful lines in a briefing: a normal thing NOT happening is a real heads-up. Say it plainly.",
      # No quoted sentence and no sample group: a fixed example was read as a
      # fact about the day it was sent on, and a group is any word two chore
      # names share, so filling one in can quote a word that is no kind of day.
      jobs:      "Jobs listed under one name are one job, and the job is what the DAY is: say the name once, as the day it makes.",
      # It rides on a job that is already being mentioned; it never puts one
      # there. A multiplier is worth a few words of "and there's extra in it for
      # you", not a line of its own and not a reason the job came up - see
      # Familiar::Context#build_chore_buckets, where the pin decides nothing.
      hot:       "A job with a multiplier on it pays that much over the odds today. Tack it onto the job in a few words, with the multiplier exactly as the line gives it, the way you'd point out there's extra in it for them.",
      # Carries WEATHER_DIRECTIVE verbatim, and has to: Familiar::Oracle::Turn decides
      # whether the briefing was GIVEN a forecast by looking for that exact
      # string in the seed, and reads the figures back off the reply on the
      # strength of it. Reword it without the constant and the repair silently
      # stops firing - which is how eight briefings in a row went out with no
      # weather in them.
      weather:   "#{WEATHER_DIRECTIVE} Anything above an ordinary day goes in with its odds; an ordinary sunny day is the baseline and the figures already cover it.",
      week_sky:  "Any day this week worth a heads-up gets a short one.",
      # The plunge sentence used to live on the end of this one, which asked
      # for a window on every wet day - and Familiar::PlungeAdvisor only writes a
      # plunge line when the window is genuinely good, so on the days it stayed
      # quiet the model supplied one of its own and put it inside the rain.
      # A rule can only ask for what the seed is carrying, so the ask moved to
      # `:plunge`, which is pushed off the line itself.
      alpine:    "Alpine only ever comes up when the canyon is wet, so it's news by the time you're reading it. Give the hours wherever there are hours and the day on its own where there aren't.",
      # The table is code-built and goes on after the reply (Familiar::Oracle::Turn),
      # so the figures in it are never the model's to drop or reorder. Rain is
      # named as ordinary because, handed a wet week, briefings cast it as a
      # nuisance to be put up with, and here it isn't one.
      forecast:  "Their forecast goes under your message as a table, so the figures and the days are already covered. Leave them to it, and the weather needs nothing from you. Rain is good news to them - welcome weather, never a nuisance or something to get through.",
      # Only with a `Today:` sky line in the seed. Invited to describe a sky it
      # hadn't been handed, the model took one from an earlier forecast in the
      # thread and wrote snow above a sunny table.
      sky:       "Today's sky is in there. If it changes what they'd do, a few plain words about it.",
      plunge:    "One of the Alpine lines calls out a good window for a plunge. Float it once and lightly, as something the day has room for, in the hours it actually names.",
      waiting:   "Somebody in the house asked them something and it's still sitting there. Say who asked and what, so they can answer it.",
      # NOT a cap. `facts[:week]` is already `upcoming_notable`, narrowed to the
      # next couple of days by Familiar::BriefingFacts#coming_up - the selecting
      # is done in Ruby. A second selection asked of the model here would
      # contradict "All of it reaches them" three lines above it, and two
      # companions split that two different ways off the identical section.
      week:      "What's coming up is already down to the next couple of days, so every one of them reaches them - a few words each, the name and the day.",
      # "Occasionally" stays and "one at a time" goes. The rarity is a real
      # instruction - the same thought is picked every morning until it is
      # settled, so floating it daily is nagging - but the COUNT was a
      # selection the model was being asked to make from twelve lines while
      # "All of it reaches them" sat three bullets above. The section is down
      # to one line now (Familiar::BriefingFacts::STASH_FLOAT), so there is
      # nothing left to select.
      # Their words, so whatever they asked for is the instruction. The rule
      # only says where it sits and whose voice it comes out in. A Today can't
      # set anything, and the extras arrive every morning, so "remind me to"
      # in them is answered by saying it: a reminder promised or claimed here
      # is one nothing will send. A condition in one ("if the week looks
      # light") is settled here too: passed on as written, the person is asked
      # to judge the week the briefing was meant to have read for them.
      custom:    "THEY ALSO ASKED FOR is what they asked their Today to carry, in their own words. Do what it asks, in your voice, as part of the same message, and use what it hands you exactly as given. A line there asking to be reminded of something is asking for it to be said now: say the thing itself, as part of today (\"get some exercise in today\"). Nothing can be set from here and nothing follows this message, so it is never something you have set or will do later. A line starting with \"if\" is yours to settle from their day above: when it holds, do what it asks, and when it doesn't, leave the line out. Never hand the \"if\" back to them.",
      stash:     "Occasionally, and not most days, float the thing they stashed a while back and haven't come back to. Lightly, easy to wave off, and in the words it's written in, with how long it's been sitting. Renamed and read back without its age, an old thought arrives as a job somebody set them this morning.",
    }.freeze

    def applicable_rules(facts)
      rules = []
      rules << :feeling   if Array(facts[:checked]).any?
      rules << :travel    if facts[:today].any? { |i| i[:leave_by].present? }
      rules << :partner   if facts[:today].any? { |i| i[:mine] == false }
      rules << :all_day   if facts[:today].any? { |i| i[:all_day] }
      rules << :cancelled if (facts[:today] + facts[:week]).any? { |i| i[:cancelled] }
      # Only a group is said as the day; a lone job is just named.
      rules << :jobs      if facts[:jobs].any? { |job| job[:group].present? }
      rules << :hot       if facts[:jobs].any? { |j| j[:hot].present? }
      # On the HIGH, not on the block. Past mid-afternoon the figures are dropped
      # and only the week's outlook is left, and a rule asking for a high there
      # would put one back onto the briefing that decided it no longer mattered.
      tabled = Familiar::BriefingFacts.tabled?(facts)
      rules << :forecast  if tabled
      rules << :sky       if tabled && facts.dig(:weather, :notable).present?
      rules << :weather   if !tabled && facts.dig(:weather, :high).present?
      rules << :week_sky  if !tabled && facts.dig(:weather, :week).present?
      rules << :alpine    if !tabled && facts[:alpine].present? && facts[:alpine].values.flatten.compact_blank.any?
      rules << :plunge    if Familiar::PlungeAdvisor.plunge_offered?(facts.dig(:alpine, :today))
      rules << :week      if facts[:week].any?
      rules << :waiting   if Array(facts[:waiting]).any?
      rules << :stash     if Familiar::BriefingFacts.stash_lines(facts).any?
      rules << :custom    if facts[:custom].present?
      rules.map { |key| "- #{WRITING_RULES.fetch(key)}" }.join("\n")
    end

    def seed(user=nil, conversation=nil, facts: nil)
      conversation ||= (Familiar::CompanionRelay.conversation_for(user) if user)
      facts ||= Familiar::BriefingFacts.build(user, conversation)
      day     = Familiar::BriefingFacts.block(facts)
      name    = facts[:name].presence || "them"
      # Only their own lines left: the day is clear, and what they asked for
      # still goes after it.
      day     = "#{CLEAR_DAY}\n\n#{day}" if day.present? && !Familiar::BriefingFacts.day?(facts)

      prompt = <<~PROMPT.strip
        You're writing #{name}'s Today, and what you write IS the message. It goes to them exactly as you write it, and nothing follows it.

        #{GREET_DIRECTIVE} It is the first thing in the message, before any news, and it holds even if you were talking a second ago and even if this is the second in a row - a Today opens with a hello the way a letter opens with a name. Take the half of the day from `Part of day` at the top of your prompt rather than from the shape of this request; these get asked for at all hours. The words are yours, different every time, and it has to land warm rather than flat - your own kind of warm, in your own punctuation. Greet them by name, or with a plain hello.

        #{day.presence || EMPTY_DAY}

        Everything above is their day, already gathered and narrowed for you. It is the whole of it, so there's nothing to look up and nothing to work out - reframe it in your own words and pass it on.

        HOW TO SAY IT
        - All of it reaches them. Trim the words around a thing and keep the thing: a quiet day is two lines because the day is quiet, and a full one runs as long as the day does.
        - Only what's above. If it isn't there, it isn't happening today. That goes for the conversation before this too: a reminder, plan or job talked about earlier and missing from the list above has already gone off, been settled, or isn't today, so it stays out of this.
        - Call each thing by its name. The name is the part they couldn't have guessed, and a category in its place sends them to the app to find out what you meant. Work in the place when the place is the point, and a time when it changes what they'd do.
        - Round odd clock times. Say "tomorrow" for the next day, and a weekday name from two days out.
        #{applicable_rules(facts)}

        #{TONE}
      PROMPT
      prompt.gsub(/\n{3,}/, "\n\n")
    end

    # Deliver a Today briefing as a hidden Familiar turn into `conversation`. Used
    # by the scheduled broadcast (the tap path goes through
    # QuickActionsController#dispatch_invocation for its action chip).
    #
    # Returns nil while the familiar is asleep, and only then. The guard used to sit in
    # Familiar::TodayScheduler, which was fine while that was the only way here — it
    # isn't any more, the schedule is a reminder now, and Familiar::ReminderFirer
    # has never checked it. Whether the familiar is awake enough to speak unprompted is
    # a property of the BRIEFING, not of whichever thing decided it was time.
    #
    # A hand-run is exempt: someone asking for one at 2am has already answered
    # the question the guard exists to ask.
    #
    # `morning` is the reminder firing it, and only then can a check-in hold it
    # back (Familiar::BriefingHold) - asking for one by name gets it now.
    def deliver!(user, conversation, scheduled: true, morning: false)
      return nil if scheduled && defined?(Familiar::SleepGuard) && Familiar::SleepGuard.sleeping?(user)
      return nil if morning && Familiar::BriefingHold.hold!(user, conversation)

      post!(user, conversation, source: scheduled ? :today_scheduled : :quick_action)
    end

    # The Today reminder firing, as opposed to a briefing asked for by name.
    # Not an argument, because then anything that called the talent could claim
    # to be the morning; Familiar::ReminderFirer says so around the call instead.
    def from_morning(morning)
      was = ::Thread.current[:familiar_today_morning]
      ::Thread.current[:familiar_today_morning] = morning
      yield
    ensure
      ::Thread.current[:familiar_today_morning] = was
    end

    def morning?
      ::Thread.current[:familiar_today_morning] == true
    end

    def post!(user, conversation, source:)
      facts = Familiar::BriefingFacts.build(user, conversation)
      msg   = conversation.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :pending,
        body:      seed(user, conversation, facts: facts),
        metadata:  {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "source"          => source.to_s,
          "familiar_action" => "today",
          # What the seed handed over, so a pre-send repair can check the reply
          # against exactly that. It used to read whatever the model happened to
          # fetch with `get_context`, which a briefing turn is no longer offered
          # at all - see Familiar::Oracle::Turn#tools.
          "briefing"        => facts.as_json,
        },
      )
      # A line's `max` counts the briefings it went out in.
      Familiar::BriefingPrefs.stamp!(user, Array(facts[:order]).pluck(:key))
      MonitorChannel.broadcast_to(user, { id: :familiar, channel: :familiar, data: { kind: :message, message: msg.as_wire } })
      # A briefing opens on a time-of-day greeting, so the pet waves while it's
      # written if it has the gesture, and falls back to the thinking overlay if
      # it doesn't.
      Familiar::ExpressionState.greet!(conversation)
      FamiliarDeliverWorker.deliver_after_commit(msg.id)
      msg
    end
  end
end
