require "rails_helper"
require_relative "turn_helpers"

RSpec.describe Familiar::Oracle::Turn do
  include_context "a Familiar turn"

  # The morning briefing: a hidden seed marked `familiar_action: today`,
  # carrying the day Familiar::BriefingFacts built (`facts`) when there is one.
  # Repairs may only restore what the seed carried, so the facts are what they
  # read.
  def brief(rounds, body: Familiar::TodayBriefing::GREET_DIRECTIVE, facts: nil)
    answer(seed_says(body, familiar_action: "today", briefing: facts), rounds)
  end

  def weather_seed
    "#{Familiar::TodayBriefing::WEATHER_DIRECTIVE}\n#{Familiar::TodayBriefing::GREET_DIRECTIVE}"
  end

  # The Today seed carries `familiar_action: "today"`, and that marker is what
  # keeps the full chore roster out of a briefing. It is asserted at the turn
  # because it has to reach both what is offered and the talent that answers.
  # Every repair below reads the briefing's seed, so a typed turn - whatever
  # it says about the day, the weather or the chores - gets none of them.
  it "leaves an ordinary turn exactly as the model wrote it, in one round" do
    allow(WeatherService).to receive_messages(
      today_figures: { high: 93, low: 69, rain: 56, notable: "rain" },
      week_outlook:  "rain Thu & Fri",
    )
    allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return(["6pm-8pm"])

    [
      ["how's the day looking", "Quiet one today."],
      ["what's up", "Morning. Nothing else on."],
      ["what's the weather", "High of 70 today."],
      ["anything due?", "Nothing on chores right now."],
      ["say something nice", "You've got this. 💙"],
    ].each do |asked, said|
      client = run([{ text: said }], text: asked)

      expect(reply.body).to eq(said), "repaired: #{said}"
      expect(client.calls.length).to eq(1), "went again on: #{said}"
    end
  end

  describe "the Today briefing turn", :request do
    def turn_for(metadata)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "what's on today", metadata: metadata,
      )
      described_class.new(message, client: FakeFamiliarClient.new([]))
    end

    def offered_sections(turn)
      turn.send(:tools).first.dig(:parameters, :properties, :sections, :items, :enum)
    end

    # The whole day arrives in the seed now (Familiar::BriefingFacts), so a briefing
    # turn is offered no lookup at all. A model that CAN fetch twenty sections
    # reads some of them out whatever the prompt above them says, and the chore
    # roster was the loudest of them.
    it "offers an ordinary turn the whole chore roster, due-today included" do
      sections = offered_sections(turn_for({}))

      expect(sections).to include(:chores_due_today, :chores_pending_today, :chores_all)
    end

    it "hands the same narrowing to the talent that answers the call" do
      # Something actually due, because an EMPTY due-today list is withheld
      # from a briefing in its own right — see ContextTalent#without_empty_chores.
      create(:chore, name: "Gutters", created_by_user: user, marked_due_at: Time.current)
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

      reader = turn.send(:read_talents)[Familiar::Oracle::ContextTalent::NAME]
      returned = JSON.parse(reader.call({}))

      expect(returned.keys.grep(/\Achores_/)).to eq(["chores_due_today"])
    end

    # A different quick action is not a briefing, and narrowing one would be a
    # silent hole in whatever it was asked to do.
    it "leaves another quick action alone" do
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "checkin" })

      expect(offered_sections(turn)).to include(:chores_pending_today)
    end

    it "offers the briefing nothing at all to call" do
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

      expect(turn.send(:tools)).to be_empty
    end

    # Same argument as the tools, one section over. What someone is carrying
    # shapes how a companion TALKS to them, and a briefing isn't talking to
    # them - it is one message about the day with nothing following it, so a
    # rundown bending around the heaviest thing in their life is a rundown
    # nobody asked for and there is no next turn to take it back in.
    it "does not hand the briefing what they're carrying" do
      Lore.create!(user: user, content: "Sandbox: the fig tree is dying", severity: 70)

      briefing = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })
      ordinary = turn_for({})

      expect(briefing.send(:instructions)).not_to include("the fig tree is dying")
      expect(ordinary.send(:instructions)).to include("the fig tree is dying")
    end

    # The seed is the day itself, so a briefing reads it as written rather than
    # as a stand-in bracket. See Familiar::Oracle::History::ACTION_STANDINS.
    describe "what it is given to read" do
      before {
        convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "I'm sorting the Costco run")
        convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "Nice, how's it going?", metadata: { "kind" => "familiar" })
      }

      def input_for(metadata)
        seed   = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "ON TODAY", metadata: metadata)
        client = FakeFamiliarClient.new([{ text: "Morning!" }])
        described_class.run!(seed, client: client)
        client.calls.first.input
      end

      it "hands a briefing the day it was given" do
        input = input_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

        expect(input.last[:content].to_s).to include("ON TODAY")
      end

      it "hands an ordinary turn the whole thread" do
        expect(input_for({}).map { |i| i[:content].to_s }.join(" ")).to include("Costco")
      end
    end
  end

  # A stashed thought floated in a briefing is spaced in Ruby
  # (Familiar::BriefingFacts::STASH_SPACING), and the spacing is only as good as
  # the record that a float happened.
  describe "recording that a stashed thought was floated" do
    let(:lore) {
      user.lore.create!(kind: :stash, content: "Kennel auto-open idea", category: :home)
    }

    def floated(text)
      stash = [{ "id" => lore.id, "idea" => "Kennel auto-open idea", "waiting" => "7 weeks" }]
      brief([{ text: text }], body: "Their day.", facts: { "stash" => stash })
      lore.reload.surfaced_at
    end

    it "stamps the thought the briefing actually raised" do
      expect(floated("Morning! That Kennel auto-open idea is still sitting there from 7 weeks ago.")).to be_present
    end

    # Leaving it out is legal - the rule asks for the float "occasionally, and
    # not most days" - so a morning that said nothing about it has raised
    # nothing, and stamping here would take the thought away for three days
    # without him ever having heard it.
    it "stamps nothing on a morning that left it out or named something else" do
      expect(floated("Morning! Quiet one today, nothing on the calendar.")).to be_nil
      expect(floated("Morning! That front room drinks thing is still sitting there.")).to be_nil
    end

    it "leaves an ordinary turn alone" do
      run([{ text: "That Kennel auto-open idea is still sitting there." }], text: "what was that kennel thing")

      expect(lore.reload.surfaced_at).to be_nil
    end
  end

  describe "a briefing reaching back for a thought the spacing withheld" do
    let!(:warm) {
      user.lore.create!(
        kind:        :stash,
        category:    :home,
        content:     "leftover food in my fridge that needs eating",
        surfaced_at: 1.day.ago,
      )
    }

    def briefed(text)
      facts = { "stash" => [], "weather" => { "low" => 52, "high" => 76 } }
      brief([{ text: text }], body: "Their day.", facts: facts)
      reply.body
    end

    it "cuts the line that names it" do
      said = "Mooooorning! Hope the fridge mission is feeling a bit more tamed now."

      expect(briefed(said)).to eq("Mooooorning!")
    end

    # A thought nobody has floated yet is not being withheld, and past
    # BriefingFacts::STASH_SPACING the prompt is free to float it again.
    it "lets it through when never floated, or once the spacing has run out" do
      said = "Mooooorning! Hope the fridge mission is feeling a bit more tamed now."

      warm.update!(surfaced_at: nil)
      expect(briefed(said)).to eq(said)

      warm.update!(surfaced_at: 4.days.ago)
      expect(briefed(said)).to eq(said)
    end
  end

  # A briefing can't set anything, so a reminder it says it is setting never
  # exists, and they skip setting their own on its word.
  describe "a briefing saying it set something up" do
    def briefed(text)
      brief([{ text: text }], body: "Their day.", facts: { "weather" => { "low" => 27, "high" => 45 } })
      reply.body
    end

    it "cuts the sentence and keeps the rest" do
      said = "Morning, Eve!! Your 7pm flower bed check is on. I'm setting a reminder for 7pm " \
             "too, so it reaches you even if you don't look at the calendar.\n\nQuiet day otherwise."

      expect(briefed(said)).to eq("Morning, Eve!! Your 7pm flower bed check is on.\n\nQuiet day otherwise.")
    end

    it "leaves a reminder that already exists, said as one, alone" do
      said = "Morning, Eve!! Your flower bed reminder rings at 7pm."

      expect(briefed(said)).to eq(said)
    end
  end

  # The clock line copied out as an opener, and a bold label on a line of its
  # own, made a catch-up read like a form.
  describe "a briefing that reads like a form" do
    def briefed(text)
      brief([{ text: text }], body: "Their day.", facts: { "weather" => { "low" => 27, "high" => 45 } })
      reply.body
    end

    it "loses the date stamp and the heading, and keeps everything under them" do
      said = "Mon 2026-12-28 at 8am, Rocco. Hope your morning's off to a good start.\n\n" \
             "**Today's on your plate:**\n\n**12pm:** Chelsea's PSYT.\n\n**Jobs today:** Shower."
      body = briefed(said)

      expect(body).not_to include("2026-12-28", "Today's on your plate")
      expect(body).to start_with("Hope your morning's off to a good start.\n\n")
      expect(body).to include("Chelsea's PSYT.", "Shower.")
    end

    it "leaves a briefing that opened like a person alone" do
      said = "Morning, Rocco! **12pm:** Chelsea's PSYT."

      expect(briefed(said)).to eq(said)
    end
  end

  describe "a briefing written in the ordinary voice of somebody's day" do
    def briefing_turn
      message = seed_says(Familiar::TodayBriefing.seed(user), familiar_action: "today")
      turn = described_class.new(message, client: FakeFamiliarClient.new([]))
      # `converse` sets this; asking `start_over?` on its own has to stand in for
      # it, or the budget check compares against nil.
      turn.instance_variable_set(:@deadline, Time.current + described_class::TURN_BUDGET_SECONDS)
      turn
    end

    # The passive arm, which is the one that actually fired. The sentence itself
    # may still be trimmed by Familiar::DayClaim - a briefing naming a day the seed
    # said nothing about is a false fact whatever else is true of it - and that is
    # the correct scrubber doing the correct thing. What must not happen is the
    # whole briefing being replaced by a receipt.
    it "is not retracted for saying where something already is" do
      said = "Hey hey! High of 79 and low of 52, with rain coming Monday. " \
                 "Trash night is Thursday, and that's on your calendar."
             brief([{ text: said }], body: Familiar::TodayBriefing.seed(user))

      expect(reply.metadata["retracted_claim"]).to be_nil
      expect(reply.body).not_to eq(described_class::SILENT_BODY)
      expect(reply.body).to include("Hey hey!")
    end

    it "is not retracted however that sentence is turned" do
      [
        "Those are all on your list already.",
        "Hey hey! The dentist and the school run are both scheduled.",
        "Morning! Your two reminders for the afternoon are set.",
        "Hi! That one's logged from yesterday, so it's off your plate.",
      ].each do |honest|
        brief([{ text: honest }], body: Familiar::TodayBriefing.seed(user))

        expect(reply.metadata["retracted_claim"]).to be_nil, "wrongly retracted: #{honest}"
      end
    end

    # Four model calls, not one, and two of them went on the retry: `start_over?`
    # asks the same three arms, so it fired first and the retraction then fired on
    # the second attempt's words. Asked directly, because a full run has its own
    # reasons to go round again (a dropped fact is one, and a legitimate one).
    it "does not spend a second attempt on those three arms" do
      turn = briefing_turn
      said = { text: "Hey hey! Trash night is Thursday, and that's on your calendar.", proposals: [] }

      expect(turn.send(:start_over?, said, 1)).to be(false)
    end

    # The stand-down is scoped to the three arms about Familiar having ACTED.
    # Everything that checks the briefing against its own SEED still runs, and
    # `dropped_briefing_facts` is the one that shares this method.
    it "still starts over when the briefing dropped what the seed handed it" do
      turn = briefing_turn
      dropped = { text: "Hey hey! Nothing much on.", proposals: [] }
      allow(turn).to receive(:dropped_briefing_facts).and_return([:weather])

      expect(turn.send(:start_over?, dropped, 1)).to be(true)
    end

    # And an ordinary turn is untouched: the same sentence off a typed message is
    # still a claim about Familiar, because a typed message asked for something.
    it "still retracts the same sentence on a turn somebody asked for" do
      allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil])
      run([{ text: "Those are all on your list already." }], text: "add milk and eggs")

      expect(reply.metadata["retracted_claim"]).to be(true)
    end
  end

  describe "a briefing that opens cold" do
    def briefing(rounds, seed: Familiar::TodayBriefing.seed(user))
      brief(rounds, body: seed)
    end

    # Whatever went on the front has to be a hello by the same test that found
    # it missing, in the words of the pet whose thread it is.
    it "has one of the pet's own greetings put on the front, without spending another round" do
      cold   = "Pretty quiet day on your side. The only thing I see is a noon supply run."
      client = briefing([{ text: cold }])
      hellos = Familiar::VoiceLines.lines_for(convo.familiar_theme, Familiar::TodayBriefing.greeting_kind(user)).pluck(:say)

      expect(client.calls.length).to eq(1)
      expect(reply.body).to end_with(cold)
      expect(reply.body).to match(described_class::GREETING_OPENER_RX)
      expect(hellos.any? { |hello| reply.body.start_with?(hello) }).to be(true)
    end

    it "leaves a briefing that already greeted alone" do
      client = briefing([{ text: "Hey hey, Rocco! Quiet one today, just the noon run." }])

      expect(client.calls.length).to eq(1)
      expect(reply.body).to start_with("Hey hey, Rocco!")
    end

    # Mid-conversation is still a Today, and a Today opens with a hello.
    it "greets even when they were talking a moment ago" do
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "what's up", created_at: 2.minutes.ago,
      )
      briefing([{ text: "Quiet one today, just the noon run." }])

      expect(reply.body).to match(described_class::GREETING_OPENER_RX)
    end

    # The seed is what says a hello was wanted. If somebody edits that directive
    # out, the fallback has to stop rather than argue with the prompt.
    it "puts nothing on a briefing whose seed never asked" do
      client = briefing([{ text: "Quiet one today." }], seed: "What's on for TODAY, forward-looking.")

      expect(client.calls.length).to eq(1)
      expect(reply.body).to eq("Quiet one today.")
    end


    # The tone profiles ask for stretched, varied openers, so the check has to
    # accept them or it would fight the instruction it's enforcing.
    it "accepts every shape of hello the personas actually write" do
      [
        "Mooooorning! ",
        "Good morning! ",
        "Morning! ",
        "Hey hey, Rocco! ",
        "Hellooooooo there. ",
        "Hiii! ",
        "Well hello! ",
        "Good evening. ",
        "Howdy! ",
        "☀️ Morning! ",
        "Happy Tuesday! ",
        # A stray marker still has to be stripped before the hello is looked
        # for, or a leaked one turns a greeting into a missing one.
        "[[mood:happy]]Hey there! ",
        # The dropped-g and comma forms still have to pass after the possessive
        # lookahead went on — they're the shapes it sits closest to.
        "Mornin', ",
        "Morning, Rocco. ",
        "Evenin'! ",
        # `happy \w+` is deliberately left without the lookahead, so the day
        # taking a possessive doesn't cost the hello.
        "Happy Friday's here! ",
      ].each { |opener|
        body = opener.sub(described_class::STRAY_MARKER_RX, "")
        expect(body).to match(described_class::GREETING_OPENER_RX), "expected #{opener.inspect} to read as a greeting"
      }
    end

    it "does not mistake the news for a hello" do
      [
        "Pretty quiet day on your side.",
        "You've got a few chores sitting up today.",
        "Good little start. The big one on deck is Cymbalta.",
        "Nothing pressing today.",
      ].each { |body|
        expect(body).not_to match(described_class::GREETING_OPENER_RX)
      }
    end

    # The time of day as a sentence's subject is not a greeting, and `\b` can't
    # tell the difference because an apostrophe is already a word boundary.
    it "does not read the time of day as a hello when it's the subject" do
      [
        "Morning's pretty light on your side.",
        "Morning’s pretty light on your side.",
        "Evening's shaping up busy.",
        "Afternoon's wide open.",
        "Nights are the only time that works.",
      ].each { |body|
        expect(body).not_to match(described_class::GREETING_OPENER_RX), "#{body.inspect} read as a greeting"
      }
    end
  end

  # The punctuation of a hello belongs to whoever is saying it.
  #
  # It is what a calm companion and a bouncy one are meant to differ on, so no
  # repair touches it; the seed asks for warm rather than flat and leaves the
  # rest to the voice files.
  describe "a briefing that opens on a flat period" do
    it "leaves the opener's punctuation exactly where the model put it" do
      [
        "Morning. Not much on your plate today.",
        "Good morning, Rocco. Quiet one.",
        "Hey hey! Quiet one today.",
        ].each do |said|
          brief([{ text: said }], body: Familiar::TodayBriefing.seed(user))

          expect(reply.body).to eq(said)
        end
      end
  end

  # An affirmation is meant to be about their day, and the checkable half of
  # that is whether it looked at anything at all before writing.
  describe "an affirmation written without looking" do
    def affirmation(rounds)
      answer(seed_says("Give me one warm affirmation.", familiar_action: "affirmation"), rounds)
    end

    it "sends it back to look at their day" do
      client = affirmation([{ text: "You've got this. 💙" }, { text: "Three days running on the dishes." }])

      expect(client.calls.length).to eq(2)
      expect(client.calls.last.input.last[:content]).to eq(described_class::AFFIRMATION_NUDGE)
      expect(reply.body).to eq("Three days running on the dishes.")
    end

    it "leaves one that was built on something alone" do
      client = affirmation([
        { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_events"] } }] },
        { text: "You've got this. 💙" },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.body).to eq("You've got this. 💙")
    end

  end

  # A departure time is a figure the prompt asks for and the model drops, so
  # it is composed in Ruby and put on the end, like the weather below.
  describe "a briefing that named the item and not the clock" do
    let(:yoga) { { id: 1, time: "9:20 AM", title: "Yoga", leave_by: "8:46 AM", drive_min: 33 } }
    let(:facts) { { name: "Rocco", today: [yoga], due: [], jobs: [], week: [], stash: [], weather: {}, alpine: {} } }

    before { allow(Familiar::BriefingFacts).to receive(:build).and_return(facts) }

    def briefing(text, day: facts)
      brief([{ text: text }], body: Familiar::TodayBriefing.seed(user), facts: day.as_json)
    end

    it "puts the departure time on the end, behind what it wrote" do
      briefing("Morning! You've got Yoga first, with a pretty full drive before it.")

      expect(reply.body).to start_with("Morning! You've got Yoga first")
      expect(reply.body).to include("Yoga: leave by 8:46 AM, about 33 minutes' drive.")
    end

    it "leaves a briefing that already gave the figure alone" do
      briefing("Morning! Yoga at 9:20 - out the door by 8:46 to make it.")

      expect(reply.body).not_to include("leave by")
    end

    # An item it chose to leave out is a judgement it's allowed to make, and a
    # clock time with nothing attached to it is worse than the omission.
    it "says nothing about an item the briefing never raised" do
      briefing("Morning! Quiet one - nothing on the calendar until this evening.")

      expect(reply.body).not_to include("8:46")
    end

    # A briefing rarely types an item's title verbatim, but naming it prints its
    # clock time.
    describe "an item the briefing called by a different name" do
      let(:chai) {
        { id: 2, time: "12:00 PM", title: "Pick up chai from LOC", leave_by: "11:21 AM", drive_min: 34 }
      }

      before { allow(Familiar::BriefingFacts).to receive(:build).and_return(facts.merge(today: [chai])) }

      def chai_briefing(text)
        briefing(text, day: facts.merge(today: [chai]))
      end

      it "counts the item's own start time as naming it" do
        chai_briefing("Morning! You've got chai pickup at 12:00 PM, so the midday is busy.")

        expect(reply.body).to include("Pick up chai from LOC: leave by 11:21 AM, about 34 minutes' drive.")
      end

      it "counts the hour written without its minutes" do
        chai_briefing("Morning! Chai pickup at 12 PM, then the afternoon is yours.")

        expect(reply.body).to include("leave by 11:21 AM")
      end

      # The guard is still a guard: a time that isn't this item's doesn't name
      # it, or every briefing with a clock in it would collect every departure.
      it "is not satisfied by some other item's time" do
        chai_briefing("Morning! Swim's at 12:30 PM and that's the lot.")

        expect(reply.body).not_to include("11:21")
      end

      it "still leaves a briefing that gave the figure alone" do
        chai_briefing("Morning! Chai at 12:00 PM - out the door by 11:21 to make it.")

        expect(reply.body).not_to include("leave by")
      end
    end

    # The day arrives in the seed, so there is no lookup round in front of the
    # writing round.
    it "spends no extra round on it" do
      client = brief(
        [{ text: "Morning! You've got Yoga first thing." }],
        body: Familiar::TodayBriefing.seed(user),
      )

      expect(client.calls.length).to eq(1)
    end
  end

  # Every item and every group of jobs the seed carried has to be said, not
  # only the weather and the leave-by times.
  describe "a briefing that never mentioned the day" do
    let(:facts) {
      {
        "name"  => "Rocco",
        "today" => [
          { "time" => "11:00 AM", "title" => "Care giver meeting", "mine" => false, "owner" => "Chelsea" },
          { "time" => "9:00 PM", "title" => "Drinky with Carlos & Lil!" },
        ],
        "jobs"  => [
          { "id" => 1, "name" => "Gather trash", "group" => "trash" },
          { "id" => 2, "name" => "Fold Laundry" },
        ],
      }
    }

    def briefing(rounds)
      brief(rounds, facts: facts)
    end

    it "goes again, naming what it left out" do
      full   = "Morning! Chelsea has a care giver meeting at 11, drinks with Carlos & Lil at 9, and it's trash day."
      client = briefing([{ text: "Morning! Not much on deck from here." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Care giver meeting")
      expect(nudges(client)).to include("Drinky with Carlos & Lil!")
      expect(nudges(client)).to include("the jobs on today")
      expect(reply.body).to eq(full)
    end

    # Jobs are meant to be summarized - five bin rows becoming "it's trash day"
    # is the rule working - and reach a sentence conjugated ("laundry to fold"),
    # so the WORDS are matched rather than the row. An item's own clock time
    # counts as naming it - see named_in?.
    it "takes a summarized job, a conjugated one, or an item's time as said" do
      [
        "Morning! Chelsea's care giver meeting is at 11:00 AM, drinks at 9:00 PM, and it's trash day.",
        "Morning! Chelsea's meeting is at 11:00 AM, drinks at 9:00 PM, laundry to fold, and it's trash day.",
        "Morning! Chelsea's got something at 11:00 AM and you're out at 9:00 PM. Trash day too.",
      ].each do |said|
        client = briefing([{ text: said }])

        expect(client.calls.length).to eq(1), "went again on: #{said}"
        expect(reply.metadata["repairs"]).to be_blank
      end
    end

  end

  # Trash and recycling are groups of their own, and one group's words must
  # not answer for the other.
  describe "a briefing that dropped one group of jobs" do
    let(:facts) {
      {
        "name" => "Rocco",
        "jobs" => [
          { "id" => 15, "name" => "Gather trash", "group" => "trash" },
          { "id" => 19, "name" => "Take trash cans out", "group" => "trash", "hot" => "2x" },
          { "id" => 17, "name" => "Take out trash bags", "group" => "trash" },
          { "id" => 14, "name" => "Gather recycling", "group" => "recycling" },
          { "id" => 16, "name" => "Take out recycling", "group" => "recycling" },
        ],
      }
    }

    def briefing(rounds)
      brief(rounds, facts: facts)
    end

    it "names the group it lost" do
      full   = "Morning! It's trash day, and the recycling goes out too."
      client = briefing([
        { text: "Morning! Gather trash, Take trash cans out, and Take out trash bags today." },
        { text: full },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the recycling jobs")
      expect(reply.body).to eq(full)
    end

    it "takes both groups summarized as said" do
      client = briefing([{ text: "Morning! It's trash and recycling day." }])

      expect(client.calls.length).to eq(1)
    end

    # "Gather trash" and "Gather recycling" both leave "Gather", so a shared
    # word cannot tell the two groups apart.
    it "does not let a shared word answer for the group that went missing" do
      client = briefing([
        { text: "Morning! Gather trash and get the cans out today." },
        { text: "Morning! It's trash and recycling day." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the recycling jobs")
    end

    # A day that lost every chore it had is answered by summarizing them, not
    # by a sentence each, so that stays the one blanket line.
    it "asks for the jobs as a whole when nothing at all was said" do
      client = briefing([
        { text: "Morning! Looks pretty light so far." },
        { text: "Morning! It's trash and recycling day." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the jobs on today")
      expect(nudges(client)).not_to include("the recycling jobs")
    end
  end

  # The rest of the week is held to the same rule as today: every item the
  # seed carried is said.
  describe "a briefing that dropped the rest of the week" do
    let(:facts) {
      {
        "name"  => "Rocco",
        "today" => [{ "time" => "10:00 AM", "title" => "Hair trim" }],
        "week"  => [
          { "day" => "Friday", "time" => "all day", "title" => "Last Day at OCS" },
          { "day" => "Sunday", "time" => "6:00 PM", "title" => "Jake 30th Surprise Bday" },
        ],
      }
    }

    def briefing(rounds)
      brief(rounds, facts: facts)
    end


    it "goes again, naming the ones it left out" do
      full = "Morning! Hair trim at 10:00 AM. Friday is your last day at OCS, and Jake 30th Surprise Bday is Sunday."
      client = briefing([{ text: "Morning! Hair trim at 10:00 AM, and rain later in the week." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Last Day at OCS on Friday")
      expect(nudges(client)).to include("Jake 30th Surprise Bday on Sunday")
      expect(reply.body).to eq(full)
    end

    # Every row in the week is already `upcoming_notable`, so every one of them
    # is meant to be said - there is no second cap to pick a few.
    it "is satisfied only when all of them are there" do
      client = briefing([
        { text: "Morning! Hair trim at 10:00 AM. Friday is your Last Day at OCS." },
        { text: "Morning! Hair trim at 10:00 AM. Last Day at OCS Friday, Jake 30th Surprise Bday Sunday." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Jake 30th Surprise Bday on Sunday")
      expect(nudges(client)).not_to include("Last Day at OCS on Friday")
    end

    # The same appointment on two days. Naming today's used to satisfy the week
    # one as well - same title, same time - and the week quietly lost a row.
    describe "an item on today with a twin later in the week" do
      let(:facts) {
        {
          "name"  => "Chelsea",
          "today" => [{ "time" => "9:00 AM", "title" => "IT" }],
          "week"  => [{ "day" => "next Saturday", "time" => "9:00 AM", "title" => "IT" }],
        }
      }

      it "still asks for the one later in the week" do
        client = briefing([
          { text: "Morning! IT at 9:00 AM today." },
          { text: "Morning! IT at 9:00 AM today, and again next Saturday." },
        ])

        expect(client.calls.length).to eq(2)
        expect(nudges(client)).to include("IT on next Saturday")
      end

      it "is satisfied once the day is named" do
        client = briefing([
          { text: "Morning! IT at 9:00 AM today, and the same again next Saturday." },
        ])

        expect(client.calls.length).to eq(1)
      end
    end

    it "goes out first try when the week is all there" do
      client = briefing([
        { text: "Morning! Hair trim at 10:00 AM. Last Day at OCS Friday, Jake 30th Surprise Bday Sunday." },
      ])

      expect(client.calls.length).to eq(1)
      expect(reply.metadata["repairs"]).to be_blank
    end

    it "says nothing about a week with nothing in it" do
      facts["week"] = []
      client = briefing([{ text: "Morning! Hair trim at 10:00 AM." }])

      expect(client.calls.length).to eq(1)
    end
  end

  # A reminder due today is news like any other item.
  describe "a briefing that dropped the reminder due today" do
    let(:facts) {
      {
        "name" => "Eve",
        "due"  => [{ "body" => "Check the front flower bed.", "kind" => "reminder", "fire_at" => "Thu 7pm" }],
      }
    }

    def briefing(rounds)
      brief(rounds, facts: facts)
    end


    it "goes again, naming the reminder and its time" do
      full = "Morning, Eve! Check the front flower bed at 7 tonight."
      client = briefing([{ text: "Morning, Eve! Those are already set and firing on schedule." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Check the front flower bed at 7pm")
      expect(reply.body).to eq(full)
    end

    it "takes the reminder's time as naming it" do
      client = briefing([{ text: "Morning, Eve! The flower bed wants a look at 7pm." }])

      expect(client.calls.length).to eq(1)
    end
  end

  # The day's figures are the line a briefing most often skips, so they are
  # composed in Ruby and put on, the same way a missing hello is.
  describe "a briefing that came back with no weather in it" do
    let(:figures) { { high: 93, low: 69, rain: 56, notable: "rain" } }

    before { allow(WeatherService).to receive(:today_figures).and_return(figures) }

    # The seed only carries the weather directive when there really were figures
    # to give, so it stands in for "was weather asked for on this turn".
    def briefing(rounds, seed: weather_seed)
      brief(rounds, body: seed)
    end

    it "puts the high, the low and notable odds on the end, behind the briefing" do
      briefing([{ text: "Hey! Just the noon supply run today." }])

        expect(reply.body).to start_with("Hey! Just the noon supply run today.")
      expect(reply.body).to include("High of 93°F today, low of 69°F")
      expect(reply.body).to include("56% chance of rain")
    end

    it "leaves an ordinary day at just the figures" do
      allow(WeatherService).to receive(:today_figures).and_return(high: 78, low: 55, rain: 5, notable: nil)
      briefing([{ text: "Hey! Just the noon supply run today." }])

        expect(reply.body).to end_with("High of 78°F today, low of 55°F.")
    end

    # A figure stapled on the end reads as injected rather than talked about, so
    # a dropped fact goes back to the model with the draft and a note naming it
    # first. The staple stays behind that: a briefing missing the weather is
    # worse than one wearing it awkwardly.
    it "asks for it again, naming the fact, rather than writing it on the end" do
      client = briefing([
        { text: "Hey! Just the noon supply run today." },
        { text: "Hey! 93 out today, down to 69 tonight, and just the noon supply run." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the day's high and low")
      expect(reply.body).to eq("Hey! 93 out today, down to 69 tonight, and just the noon supply run.")
      expect(reply.metadata["repairs"]).to be_blank
    end

    # And only then. Silence twice over is still worse than an awkward line.
    it "falls back to the end of the message when the second attempt drops it too" do
      said = "Hey! Just the noon supply run today."
      briefing([{ text: said }, { text: said }])

      expect(reply.body).to include("High of 93°F today")
    end

    # The whole point is that the model's own sentence is better - it can put
    # the figures where they belong instead of on the end.
    it "leaves a briefing that already said it alone, figures, degree sign or word" do
      [
        "Hey! 93 out today, down to 69 tonight. Just the noon run.",
        "Hey! Topping out around 93° later. Just the noon run.",
        "Hey! Low nineties, down to sixty-nine degrees overnight.",
      ].each do |said|
        briefing([{ text: said }])

          expect(reply.body).to eq(said)
      end
    end

    # After ~4pm `weather_block` is empty and the directive isn't in the seed at
    # all. The repair has to stop there rather than invent a forecast the
    # briefing was deliberately not given.
    it "puts nothing on a briefing whose seed carried no forecast" do
      briefing([{ text: "Evening! Nothing left tonight." }], seed: Familiar::TodayBriefing::GREET_DIRECTIVE)

      expect(reply.body).to eq("Evening! Nothing left tonight.")
    end

    it "puts nothing on when there are no figures to put on" do
      allow(WeatherService).to receive(:today_figures).and_return(nil)
      briefing([{ text: "Hey! Just the noon supply run today." }])

      expect(reply.body).to eq("Hey! Just the noon supply run today.")
    end

  end

  # The week's flagged weather, held to the same rule as today's figures.
  describe "a briefing that dropped the week's rain" do
    before { allow(WeatherService).to receive(:week_outlook).and_return("rain Thu & Fri") }

    # Stamped off the service the way Familiar::BriefingFacts builds it, because
    # the repair reads the seed and not the forecast - see seed_week_outlook.
    def briefing(rounds)
      brief(rounds, facts: { "weather" => { "week" => WeatherService.week_outlook(user: user) } })
    end

    it "puts the flagged days on the end, behind what the model wrote" do
      briefing([{ text: "Morning! Quiet one - just the noon run." }])

      expect(reply.body).to start_with("Morning! Quiet one - just the noon run.")
      expect(reply.body).to include("Rain Thursday & Friday this week.")
    end

    it "leaves a briefing that flagged the days itself alone" do
      briefing([{ text: "Morning! Quiet one, though Thu and Fri are looking wet." }])

      expect(reply.body).not_to include("this week.")
    end

    # Every flagged day has to be said. See Familiar::TodayBriefing.week_said?.
    it "is not satisfied by only some of the flagged days, or by today's own odds" do
      [
        "Morning! Quiet one, though Thu is looking wet.",
        "Morning! 20% chance of rain today, otherwise quiet.",
      ].each do |said|
        briefing([{ text: said }])

        expect(reply.body).to include("Rain Thursday & Friday this week."), "satisfied by: #{said}"
      end
    end

    it "says nothing on an unremarkable week" do
      allow(WeatherService).to receive(:week_outlook).and_return(nil)
      briefing([{ text: "Morning! Quiet one." }])

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the figures above: the model gets told what it left out and
    # writes it in, and the append is what happens when that fails too.
    it "asks for it again rather than writing it on the end" do
      client = briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, with rain Thu and Fri." },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.metadata["repairs"]).to be_blank
    end

    # The briefing and the forecast refresh both run on the hour, so a repair
    # reading the forecast again could see a newer week than the seed did and
    # leave the message disagreeing with itself.
    it "holds the draft to the week the seed carried, not a fresher one" do
      allow(WeatherService).to receive(:week_outlook).and_return("rain Thu, Fri & Sat, windy Sun")
      brief(
        [{ text: "Morning! Rain is in the mix Thu and Fri this week." }],
        facts: { "weather" => { "week" => "rain Thu & Fri" } },
      )

      expect(reply.body).to eq("Morning! Rain is in the mix Thu and Fri this week.")
      expect(reply.metadata["repairs"]).to be_blank
    end

    # The other direction, and the reason there is no live fallback: a week the
    # seed found calm is a week the briefing was never handed, and a repair may
    # only ever restore something it was given.
    it "puts nothing on when the seed carried no week at all" do
      brief([{ text: "Morning! Quiet one." }], facts: {})

      expect(reply.body).to eq("Morning! Quiet one.")
    end

  end

  # Items on someone else's calendar (`mine: false`) are theirs, and a
  # briefing that hands them over as the reader's own is wrong about whose day
  # it is. See Familiar::Oracle::Turn#unowned_items.
  describe "a briefing that handed over somebody else's day" do
    let(:partner_facts) {
      {
        "name"  => "Rocco",
        "today" => [
          {
            "id"    => 1,
            "time"  => "1:00 PM",
            "title" => "LOC meeting",
            "mine"  => false,
            "owner" => "Chelsea",
          },
          {
            "id"    => 2,
            "time"  => "6:00 PM",
            "title" => "Moon wreath crafts with Mary",
            "mine"  => false,
            "owner" => "Chelsea",
          },
        ],
      }
    }

    def briefing(rounds, facts: partner_facts)
      brief(rounds, facts: facts)
    end

    it "sends it back, naming whose each one is, rather than telling them it is theirs" do
      client = briefing([
        { text: "Hey hey! You've got the LOC meeting at 1pm with Chelsea, then Moon wreath crafts with Mary at 6pm." },
        { text: "Hey hey! Chelsea has her LOC meeting at 1pm, and her Moon wreath crafts with Mary at 6pm." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("LOC meeting", "Moon wreath crafts with Mary", "Chelsea's")
      expect(reply.body).to include("Chelsea has her LOC meeting")
    end

    # Every way a briefing has actually said it right, and none of them is the
    # order the rule asks for twice over. A check that only passed "who, what,
    # when" would send correct drafts round again.
    it "leaves a draft that says whose they are alone, however the sentence runs" do
      [
        "Hey hey! Chelsea's LOC meeting is at 1pm, and a hair trim for Chelsea at 6pm.",
        "Hey hey! At 1pm, Chelsea has the LOC meeting. At 6pm it is her Moon wreath crafts with Mary.",
      ].each do |said|
        client = briefing([{ text: said }])

        expect(client.calls.length).to eq(1), "sent back: #{said}"
      end
    end

    # The other guard owns this case: an item nobody mentioned is `unnamed_agenda`,
    # and counting it twice would put it in the nudge twice.
    it "says nothing about an item the draft never named" do
      seed = seed_says(
        Familiar::TodayBriefing::GREET_DIRECTIVE,
        familiar_action: "today",
        briefing:        partner_facts,
      )
      turn = described_class.new(seed, client: FakeFamiliarClient.new([]))

      expect(turn.send(:unowned_items, "Hey hey! Nice quiet one.")).to be_empty
    end

    it "leaves their own items alone" do
      mine = {
        "name"  => "Rocco",
        "today" => [{ "id" => 3, "time" => "1:00 PM", "title" => "Standup", "mine" => true }],
      }
      client = briefing([{ text: "Hey hey! You've got Standup at 1pm." }], facts: mine)

      expect(client.calls.length).to eq(1)
    end
  end

  # The third piece of the same weather rule: the seed asks for today's rain
  # windows in Alpine by their times.
  describe "a briefing that dropped today's rain hours" do
    before { allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return(["6pm-8pm", "11pm-12am"]) }

    # A repair may only restore what the SEED carried, so the seed carries it.
    def alpine_facts
      { "today" => ["Rain in Alpine 6pm-8pm"], "week" => [] }
    end

    def briefing(rounds, alpine: alpine_facts)
      brief(rounds, facts: { "alpine" => alpine })
    end

    it "puts the hours on the end, behind what the model wrote" do
      briefing([{ text: "Morning! Quiet one - just the noon run." }])

      expect(reply.body).to start_with("Morning! Quiet one - just the noon run.")
      expect(reply.body).to include("Rain in Alpine 6pm-8pm and 11pm-12am.")
    end

    # The model's own sentence is better every time - it can put the hour in a
    # line that belongs to the rest of the message.
    it "leaves a briefing that gave an hour itself alone, however the clock is spaced" do
      ["Morning! Rain moving through Alpine from 6pm.", "Morning! Alpine gets wet around 6 PM."].each do |said|
        briefing([{ text: said }])

        expect(reply.body).not_to include("Rain in Alpine 6pm-8pm")
      end
    end

    # Only the START of a window is looked for, so an end hour on its own is
    # not the sentence the rule asked for.
    it "is not satisfied by the odds without an hour" do
      briefing([{ text: "Morning! 80% chance of rain in Alpine today." }])

      expect(reply.body).to include("Rain in Alpine 6pm-8pm and 11pm-12am.")
    end

    it "says nothing on a dry day" do
      allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return([])
      briefing([{ text: "Morning! Quiet one." }])

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the figures above: the model gets told what it left out and
    # writes it in, and the append is what happens when that fails too.
    #
    # The retry names BOTH windows, because the check is per window now - one of
    # two is a partial answer and the missing one gets appended, which is the
    # whole point of the change.
    it "asks for it again rather than writing it on the end" do
      client = briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, rain in Alpine 6pm-8pm and 11pm-12am." },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.metadata["repairs"]).to be_blank
    end

    # Each window is checked on its own, so one left out is the one appended.
    it "appends only the window a second attempt still left out" do
      briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, rain in Alpine 6pm-8pm." },
      ])

      expect(reply.body).to include("Rain in Alpine 11pm-12am.")
      expect(reply.body).not_to include("6pm-8pm and 11pm-12am")
    end


    # `BriefingFacts.alpine?` is `user.me?` - for everybody else the canyon is a
    # town half an hour away whose forecast they have no reason to hear - and
    # the facts are empty on a dry day. Reading that decision off the seed
    # covers both, and it is the only thing a repair is allowed to look at.
    describe "a seed with no Alpine in it" do
      it "leaves the briefing alone and spends no second attempt asking for it" do
        client = briefing([{ text: "Morning! Quiet one." }], alpine: {})

        expect(client.calls.length).to eq(1)
        expect(reply.body).to eq("Morning! Quiet one.")
      end
    end
  end

  # Alpine's week goes in with its odds: a list of days with the figures taken
  # out reads every day as the same, and a low chance as an all-clear.
  describe "a briefing that dropped the odds on Alpine's week" do
    before { allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return([]) }

    # As Familiar::PlungeAdvisor.loose_rain writes them, and read off the seed -
    # there is nothing to re-forecast, so the repair cannot invent a figure.
    def alpine_facts
      {
        "today" => [],
        "week"  => [
          "Monday, rain at 27% - the forecast has no hours that far out, so the day on its own is the whole of it",
          "Thursday, rain at 100% - the forecast has no hours that far out, so the day on its own is the whole of it",
        ],
      }
    end

    def briefing(rounds, alpine: alpine_facts, week: nil)
      facts = { "alpine" => alpine }
      facts["weather"] = { "week" => week } if week
      brief(rounds, facts: facts)
    end

    # A day list with the figures taken out is a complete-looking sentence, so
    # what it wants is the missing token where the claim already is - not a
    # second weather paragraph underneath saying the same days over again.
    it "writes the figures into the sentence that gave only the days, and records the repair" do
      briefing([
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
      ])

      expect(reply.body).to eq("Morning! Rain odds on Monday (27%) and Thursday (100%) up the canyon.")
      expect(reply.metadata["repairs"]).to include("alpine_week_odds")
    end

    it "puts the figures on the end when the draft never raised the days" do
      briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one." },
      ])

      expect(reply.body).to end_with("In Alpine, Monday rain at 27% and Thursday rain at 100%.")
    end

    # The home forecast and the canyon's flag the same storm most weeks, and a
    # canyon figure inside a sentence about home is a wrong fact where a
    # duplicated one used to be.
    it "appends rather than writing in when the home week flagged the day too" do
      said = "Morning! Rain odds on Monday and Thursday this week."
      briefing([{ text: said }, { text: said }], week: "rain Mon")

      expect(reply.body).to eq(
        "Morning! Rain odds on Monday and Thursday (100%) this week.\n\nIn Alpine, Monday rain at 27%.",
      )
    end

    it "names only the day whose figure went missing" do
      briefing([
        { text: "Morning! Alpine is 27% Monday and wet again later in the week." },
        { text: "Morning! Alpine is 27% Monday and wet again later in the week." },
      ])

      expect(reply.body).to include("In Alpine, Thursday rain at 100%.")
      expect(reply.body).not_to include("27% and Thursday")
    end

    it "leaves a briefing that gave every figure alone" do
      briefing([{ text: "Morning! Alpine sits at 27% Monday and a flat 100% Thursday." }])

      expect(reply.body).to eq("Morning! Alpine sits at 27% Monday and a flat 100% Thursday.")
    end

    it "says nothing about a week the seed never carried" do
      briefing([{ text: "Morning! Quiet one." }], alpine: { "today" => [], "week" => [] })

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the three weather repairs above it: the model gets told what
    # it left out and writes it in, and the append is what happens when that
    # fails too.
    it "asks for it again rather than writing it on the end" do
      client = briefing([
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
        { text: "Morning! Alpine is 27% Monday, and Thursday is a flat 100%." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the rain odds on Alpine's week")
      expect(reply.metadata["repairs"]).to be_blank
    end

  end

  # Three figures side by side (now, high, low) invite printing the current
  # temperature as the low, and a right-shaped line with a wrong number gets
  # past the check for a missing one.
  describe "a briefing that gave the wrong figure" do
    let(:figures) { { high: 93, low: 69, rain: 56, notable: "rain" } }

    before { allow(WeatherService).to receive(:today_figures).and_return(figures) }

    def briefing(text)
      brief([{ text: text }], body: weather_seed)
    end

    # In place, never a second line. Two sets of figures disagreeing with each
    # other is worse than the one that was wrong.
    it "corrects a wrong low or high in place" do
      [
        "Morning! High of 93°F today, low of 70°F.",
        "Morning! High of 88°F today, low of 69°F.",
      ].each do |said|
        briefing(said)

        expect(reply.body).to eq("Morning! High of 93°F today, low of 69°F.")
      end
    end

    it "leaves a correct line completely alone" do
      briefing("Morning! High of 93°F today, low of 69°F. Just the noon run.")

      expect(reply.body).to eq("Morning! High of 93°F today, low of 69°F. Just the noon run.")
    end

    it "handles the phrasings a person writes it in" do
      briefing("Morning! Topping out at 93, with a low around 70 tonight.")

      expect(reply.body).to eq("Morning! Topping out at 93, with a low around 69 tonight.")
    end

    # A BAND, not the day's low. Rewriting this to "low 69s" turns a true
    # sentence into a broken one, which is the one way this repair could cost
    # more than the miss it fixes.
    it "does not touch a range like the low 70s" do
      briefing("Morning! High of 93°F, sitting in the low 70s until the afternoon.")

      expect(reply.body).to include("the low 70s until the afternoon")
      expect(reply.body).not_to include("low 69s")
    end

    it "leaves a temperature that isn't a high or a low alone" do
      briefing("Morning! It's 70°F out there right now. High of 93°F today, low of 69°F.")

      expect(reply.body).to include("It's 70°F out there right now")
    end


    # A repair whose job is holding the draft to its seed cannot also be a
    # fresh source of figures: the forecast can tick a degree between the two
    # reads.
    context "when the seed carried the figures itself" do
      def seeded_briefing(text, weather:)
        brief([{ text: text }], body: weather_seed, facts: { "weather" => weather })
      end

      it "holds the draft to the seed, not to a fresher forecast" do
        seeded_briefing("Morning! High of 81°F, low of 54°F.", weather: { "high" => 81, "low" => 54 })

        expect(reply.body).to eq("Morning! High of 81°F, low of 54°F.")
      end

      it "still corrects a figure the seed disagrees with" do
        seeded_briefing("Morning! High of 81°F, low of 70°F.", weather: { "high" => 81, "low" => 54 })

        expect(reply.body).to eq("Morning! High of 81°F, low of 54°F.")
      end

      # Past mid-afternoon Familiar::BriefingFacts drops the figures and keeps the
      # week, so `weather` can be present with nothing in it to correct from.
      # The week it DID carry is a fact the draft dropped, and comes back on
      # the end behind the corrected figures.
      it "falls back to the forecast when the seed carried no figures" do
        seeded_briefing("Morning! High of 93°F today, low of 70°F.", weather: { "week" => "rain Fri" })

        expect(reply.body).to start_with("Morning! High of 93°F today, low of 69°F.")
        expect(reply.body).to include("Rain Friday this week.")
      end
    end

    context "when the forecast goes under it as a table" do
      # The briefing's day starts at 4am local; before then the first row is
      # still yesterday's and isn't labelled Today.
      around { |example| travel_to(Time.utc(2026, 9, 16, 18, 0)) { example.run } }

      # Their today, which is not the server's after their evening.
      let(:today) { Time.current.in_time_zone(user.timezone).to_date }
      let(:forecast) {
        [
          {
            "date"    => today.iso8601,
            "high"    => 65,
            "low"     => 41,
            "rain"    => 60,
            "sky"     => "Rain",
            "notable" => "rain",
            "alpine"  => "1-3pm",
          },
          { "date" => today.tomorrow.iso8601, "high" => 58, "low" => 40, "rain" => 0, "sky" => "Clear" },
        ]
      }

      def tabled_briefing(text)
        facts = {
          "weather"  => { "high" => 65, "low" => 41, "notable" => "rain", "week" => "rain Wed & Fri" },
          "alpine"   => { "today" => ["Rain in Alpine 1-3pm"], "week" => ["Wednesday, rain at 80%"] },
          "forecast" => forecast,
        }
        brief([{ text: text }], facts: facts)
      end

      it "puts the table last and staples none of the week back on" do
        tabled_briefing("Morning! Bluestaq at 9:30.")

        expect(reply.body).to start_with("Morning! Bluestaq at 9:30.\n\n| | Home | Alpine |")
        expect(reply.body).to include("| Today | 🌧️ 65°/41° · 60% | 1-3pm |")
        expect(reply.body).not_to include("this week", "In Alpine")
        expect(Array(reply.metadata["repairs"])).not_to include("week_weather", "rain_hours", "alpine_week_odds", "weather")
      end

      it "is taken back out before the model sees the reply again" do
        tabled_briefing("Morning! Bluestaq at 9:30.")
        later    = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "thanks!")
        replayed = Familiar::Oracle::History.build(convo, upto: later).map { |item| item[:content].to_s }.join

        expect(replayed).to include("Bluestaq at 9:30")
        expect(replayed).not_to include("| Home |")
      end
    end
  end

  # The seed asks for an empty chore list to be left out entirely: telling
  # them it is empty still makes it the subject of a sentence, and an empty
  # list has nothing in it worth one.
  # A standing "tell them each day's weather" reminder kept folding two days
  # into one sentence, so it gets the briefing's table under it.
  describe "a reminder's turn that read the weather at home" do
    let(:days) {
      [
        { date: Familiar::Day.today(user) + 1, high: 41, low: 26, rain: 0, sky: "Clouds", clouds: 90 },
        { date: Familiar::Day.today(user) + 2, high: 42, low: 27, rain: 0, sky: "Clouds", clouds: 90 },
      ]
    }

    before {
      allow(WeatherService).to receive_messages(summary: "29°F and clear", week_days: days)
    }

    def answered(location: nil, seeded: true)
      call = { name: :check_weather, arguments: { "location" => location }.compact }
      rounds = [{ tool_calls: [call] }, { text: "Evening! Monday and Tuesday are dry." }]
      said = "Look up the forecast for the coming days and tell them each day's weather."
      seeded ? answer(seed_says(said, source: "reminder"), rounds) : run(rounds, text: said)
      reply.body
    end

    it "puts each day on its own row under the reply" do
      body = answered

      expect(body).to start_with("Evening! Monday and Tuesday are dry.\n\n| | Home |")
      expect(body.scan(/^\| \w+ \| ☁️ /).length).to eq(2)
    end

    it "adds nothing for another town, or on a turn they typed" do
      moab = { "label" => "Moab", "lat" => 38.5, "lng" => -109.5 }
      allow_any_instance_of(Familiar::TalentContext).to receive(:resolve_weather_place).and_return(moab)

      expect(answered(location: "Moab")).not_to include("| Home |")
      expect(answered(seeded: false)).not_to include("| Home |")
    end
  end

  describe "a briefing that raised chores in order to say there were none" do
    def briefing(text, jobs: [])
      brief([{ text: text }], facts: { "jobs" => jobs })
    end

    it "drops the sentence" do
      briefing("Morning! Serenity at 11:20. Nothing showing up as due on chores right now.")

      expect(reply.body).to eq("Morning! Serenity at 11:20.")
    end

    it "keeps the paragraph break after it" do
      briefing("Morning! Serenity at 11:20. Nothing on chores right now.\n\nHigh of 91°F today.")

      expect(reply.body).to eq("Morning! Serenity at 11:20.\n\nHigh of 91°F today.")
    end

    # The hello fallback then puts an opener on what's left, which is the right
    # outcome: what it dropped was the first sentence.
    it "drops it when it opens the message" do
      briefing("No chores due today. Serenity at 11:20 over in Lehi.")

      expect(reply.body).to include("Serenity at 11:20 over in Lehi.")
      expect(reply.body).not_to include("No chores due today")
    end

    # A sentence that joins the absence to something else HAS that something
    # else in it, and losing a real item is worse than leaving a note in.
    it "leaves a sentence carrying anything else alone" do
      briefing("Morning! Nothing on chores and the bins go out tonight.")

      expect(reply.body).to eq("Morning! Nothing on chores and the bins go out tonight.")
    end

    it "leaves a chore it actually named alone" do
      briefing("Morning! Refill Kitty Food is the one chore sitting there today.")

      expect(reply.body).to eq("Morning! Refill Kitty Food is the one chore sitting there today.")
    end

    # The count is only a non-fact when the list really was empty. A briefing
    # for someone with chores on it must never lose a true one.
    it "leaves it alone when the list wasn't empty" do
      briefing("Morning! Nothing showing up as due on chores right now.", jobs: [{ name: "Wipe Mirror" }])

      expect(reply.body).to include("Nothing showing up as due on chores")
    end

  end
end
