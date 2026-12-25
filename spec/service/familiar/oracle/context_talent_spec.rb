require "rails_helper"

RSpec.describe Familiar::Oracle::ContextTalent do
  let(:user)   { User.me }
  let(:convo)  { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:talent) { described_class.new(user, convo) }

  def sections_returned(requested)
    JSON.parse(talent.call({ "sections" => requested })).keys
  end

  # "Turn the fan to low" had the model check attuned_spells, find only "Fan High",
  # and tell the person it couldn't do it - while "Great Fan" (off/low/mid/high)
  # sat in sigils the whole time. Which of the two indexes a capability
  # lands in is our filing system, not something the request reveals.
  describe "the two Arcana indexes" do
    it "returns both whichever was asked for, and drags neither into an unrelated request" do
      expect(sections_returned(["attuned_spells"])).to include("attuned_spells", "sigils")
      expect(sections_returned(["sigils"])).to include("attuned_spells", "sigils")
      expect(sections_returned(["chores_all"])).to eq(["chores_all"])
    end
  end

  describe "section filtering" do
    it "keeps only sections on the allowlist" do
      expect(sections_returned(%w[chores_all not_a_real_section])).to eq(["chores_all"])
    end

    it "returns everything when nothing specific was asked for" do
      expect(sections_returned([]).length).to be > 1
    end
  end

  describe "a list named in `list`" do
    let!(:shopping) { create(:list, name: "Shopping", user: user) }
    let!(:other)    { create(:list, name: "Hardware", user: user) }

    before do
      produce = create(:section, list: shopping, name: "Produce")
      create(:list_item, list: shopping, name: "Apples", section: produce)
      create(:list_item, list: shopping, name: "Tape")
      create(:list_item, list: other, name: "Screws")
    end

    def lists_for(args)
      JSON.parse(talent.call(args))["lists"]["items"].index_by { |entry| entry["name"] }
    end

    it "carries that list's items with their sections, and no other list's" do
      lists = lists_for({ "sections" => ["chores_all"], "list" => "shopping" })

      expect(lists["Shopping"]["items"]).to contain_exactly(
        { "name" => "Apples", "section" => "Produce" },
        { "name" => "Tape", "section" => nil },
      )
      expect(lists["Hardware"]).not_to have_key("items")
    end

    it "leaves every list without items when none is named" do
      lists = lists_for({ "sections" => ["lists"], "list" => nil })

      expect(lists.values.pluck("items").compact).to be_empty
    end
  end

  # A briefing names what's due today and isn't a habit, or it says nothing
  # about chores. The full roster is WITHHELD from that turn rather than
  # discouraged: "THREE NAMES, TOTAL", "a daily is never one of your three" and
  # a re-sorted bucket all failed in a row, because a list in context gets read
  # out no matter what the sentence above it says.
  describe "a Today briefing turn" do
    let(:briefing) { described_class.new(user, convo, briefing: true) }

    def briefing_sections(requested)
      JSON.parse(briefing.call({ "sections" => requested })).keys
    end

    it "hands over the due-today list and no other chore section" do
      create(:chore, name: "Gutters", created_by_user: user, marked_due_at: Time.current)
      returned = briefing_sections([])

      expect(returned).to include("chores_due_today")
      expect(returned.grep(/\Achores_/)).to eq(["chores_due_today"])
    end

    it "refuses the full roster even when it's asked for by name" do
      expect(briefing_sections(["chores_pending_today"])).not_to include("chores_pending_today")
      expect(briefing_sections(["chores_all"])).not_to include("chores_all")
    end

    # Asking only for things this turn can't have used to come back with the
    # ENTIRE context, which is the opposite of withholding one.
    it "does not answer a refused request with everything there is" do
      expect(briefing_sections(["chores_all"]).length).to be < described_class::SECTIONS.length
    end

    it "cannot even name them: they're off the schema enum" do
      enum = described_class.schema(user: user, briefing: true)
        .dig(:parameters, :properties, :sections, :items, :enum)

      expect(enum).to include(:chores_due_today)
      expect(enum.grep(/\Achores_/)).to eq([:chores_due_today])
    end

    # The calendar's standing repeats are withheld for the same reason the
    # chore roster is: they describe an ordinary week, and whatever list is
    # present gets read out. What's left is the part of the day that differs.
    it "swaps the full calendar for the notable view" do
      returned = briefing_sections([])

      expect(returned).to include("today_notable", "upcoming_notable")
      expect(returned).not_to include("today_agenda", "upcoming_agenda")
    end

    it "leaves everything that isn't ritual alone" do
      expect(briefing_sections(["today_notable"])).to include("today_notable")
      expect(briefing_sections(["lists"])).to include("lists")
      expect(briefing_sections(["lists"])).not_to include("chores_all", "today_agenda")
    end

    # Prod 3951 signed off with "there's one reminder in play already: Today
    # briefing." That's the row that FIRED this turn — it rolls forward to
    # tomorrow the moment it goes off, landing back inside the 48h window while
    # the briefing it caused is still being written.
    describe "the reminder that caused the briefing" do
      # Mid-morning, so "3 hours from now" is unambiguously still today and the
      # day filter below has nothing to say about it.
      around { |example| travel_to(Time.utc(2026, 9, 4, 15, 0)) { example.run } }

      def reminder_bodies(talent)
        rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]
        rows.to_a.pluck("body")
      end

      let!(:own) {
        FamiliarReminder.create!(
          user: user, conversation: convo, kind: :reminder,
          body: Familiar::TodaySchedule::BODY, fire_at: 23.hours.from_now,
          recurrence: { "freq" => "daily", "at" => "08:30" },
          action: { "talent" => "today_briefing", "payload" => {} },
          metadata: { "today_briefing" => true }
        )
      }
      let!(:other) {
        FamiliarReminder.create!(
          user: user, conversation: convo, kind: :reminder,
          body: "Cover the tomatoes.", fire_at: 3.hours.from_now
        )
      }

      # Half of somebody's day can live in reminders, so this takes one row
      # rather than the section. "When's my next briefing?" is a real question,
      # so an ordinary turn keeps it, labelled so it doesn't read as their job.
      it "is withheld from the briefing it started, and labelled on an ordinary turn" do
        expect(reminder_bodies(briefing)).not_to include(Familiar::TodaySchedule::BODY)
        expect(reminder_bodies(briefing)).to include("Cover the tomatoes.")

        rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]
        expect(rows.find { |r| r["body"] == Familiar::TodaySchedule::BODY }["own_briefing"]).to be(true)
        expect(rows.find { |r| r["body"] == "Cover the tomatoes." }).not_to have_key("own_briefing")
      end
    end

    # Prod 5254, 3 Sep: Suki opened with "your propagation check is back around
    # again, and it's due at 10 AM". Reminder 52 is a four-day cadence, last
    # fired 31 Aug, next due the 4th - it was never due that day, and nothing
    # arrived at 10. The row was right; the sentence built from it was not.
    #
    # `upcoming_reminders` runs a 48-hour window and stamps "%a %-I:%M %p", so
    # tomorrow's arrived reading "Fri 10:00 AM" with nothing but a weekday name
    # to say it wasn't this morning. A four-day rhythm isn't ritual, so the
    # cadence filter didn't touch it.
    describe "a reminder that belongs to another day" do
      around { |example| travel_to(Time.utc(2026, 9, 4, 15, 0)) { example.run } }

      def reminder_bodies(talent)
        rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]
        rows.to_a.pluck("body")
      end

      let!(:today) {
        FamiliarReminder.create!(
          user: user, conversation: convo, kind: :reminder,
          body: "Feed the fish.", fire_at: 3.hours.from_now
        )
      }
      let!(:tomorrow) {
        FamiliarReminder.create!(
          user: user, conversation: convo, kind: :reminder,
          body: "Check the propagations.", fire_at: 27.hours.from_now,
          recurrence: { "freq" => "custom", "unit" => "day", "interval" => 4, "at" => "10:00" }
        )
      }

      # "What have I got coming up" is a question about the window, and every
      # turn that isn't a briefing keeps all 48 hours of it.
      it "is withheld from a briefing about today, and kept on an ordinary turn" do
        expect(reminder_bodies(briefing)).not_to include("Check the propagations.")
        expect(reminder_bodies(briefing)).to include("Feed the fish.")
        expect(reminder_bodies(talent)).to include("Check the propagations.")
      end
    end

    # Prod 4482: Byte's briefing named five of Chelsea's items and none of
    # Rocco's own - his Serenity on Thursday was in the window and went
    # unmentioned. The prompt already said a partner's calendar is NEVER the
    # briefing, in three paragraphs. So the ones with no bearing on his day
    # stop arriving, the way the chore roster and `leave_by` already do.
    describe "a partner's calendar" do
      # Every time here is placed relative to now, and the suite runs at
      # whatever o'clock it runs at: late in the evening "3 hours from now" is
      # tomorrow, and every one of these items fell out of today's window, so
      # the block passed and failed by the clock rather than by the filter it
      # is about. Pinned to a Monday morning, which is also what the weekly
      # rules below need in order to have materialized anything.
      around { |example| travel_to(Time.utc(2026, 8, 24, 15, 0)) { example.run } }

      let(:partner) { create(:user) }
      let(:hers) {
        create(:agenda, user: partner).tap { |a| AgendaShare.create!(agenda: a, user: user, permission: :viewer) }
      }
      let(:mine) { user.agendas.order(:id).first }

      def titles(talent, section="today_notable")
        JSON.parse(talent.call({ "sections" => [section] }))[section].to_a.pluck("title")
      end

      before do
        AgendaItem.create!(agenda: mine, name: "Serenity", kind: :event,
          start_at: 3.hours.from_now, end_at: 4.hours.from_now, status: :confirmed)
        AgendaItem.create!(agenda: hers, name: "Her Yoga", kind: :event,
          start_at: 6.hours.from_now, end_at: 7.hours.from_now, status: :confirmed)
        AgendaItem.create!(agenda: hers, name: "Her IT Call", kind: :event,
          start_at: 3.hours.from_now + 30.minutes, end_at: 5.hours.from_now, status: :confirmed)
      end

      # Rocco, 2026-09-04: "we WANT the partner events to be visible, we do NOT
      # want them treated as our own. 'You have yoga tomorrow' is absolutely
      # incorrect. 'Chelsea has yoga tomorrow' is accurate and acceptable."
      #
      # So the collision test stopped deciding what TODAY shows. What answers
      # prod 4482 now is the shape of the line rather than its absence:
      # Familiar::BriefingFacts puts the owner in front of the title, so the row
      # reads as hers before the model has written a word.
      # A partner's item is visible but never treated as their own: the owner
      # goes in front of the title in Familiar::BriefingFacts, the week is their
      # own, and two people doing two things at one hour is not a clash.
      it "keeps today's for a briefing, but not the week, and names no collision" do
        AgendaItem.create!(agenda: hers, name: "Her Thursday", kind: :event,
          start_at: 3.days.from_now, end_at: 3.days.from_now + 1.hour, status: :confirmed)

        expect(titles(briefing)).to include("Her Yoga", "Her IT Call", "Serenity")
        expect(titles(briefing, "upcoming_notable")).not_to include("Her Thursday")
        expect(row(briefing, "Her IT Call")).not_to have_key("collides_with")
      end

      # "Does her thing run into my Serenity?" is a real question, and an
      # ordinary turn is where it gets asked.
      it "hands over the whole lot on an ordinary turn, collisions named" do
        expect(titles(talent)).to include("Her Yoga", "Her IT Call", "Serenity")
        expect(row(talent, "Her IT Call")["collides_with"]).to eq("Serenity")
      end

      def row(talent, title)
        JSON.parse(talent.call({ "sections" => ["today_notable"] }))["today_notable"].to_a.find { |i|
          i["title"] == title
        }
      end
    end

    # Prod 4490 opened Moss's briefing with "Yoga already passed", and prod
    # 4488 had Suki volunteer that a reminder cancelled six days earlier "is
    # not coming at you today". Both are named in `today_briefing.rb` as the
    # thing not to do - "not as a summary, not as a count, not as a passing
    # note that the morning one already went", and a switched-off reminder is
    # in context "so you can ANSWER about them when asked, and for no other
    # reason". Three instances across three companions in two days, and prose
    # was the only thing holding it.
    describe "things that have already finished" do
      around { |example| travel_to(Time.utc(2026, 8, 24, 20, 0)) { example.run } }

      let(:mine) { user.agendas.order(:id).first }

      def titles(talent)
        JSON.parse(talent.call({ "sections" => ["today_notable"] }))["today_notable"].to_a.pluck("title")
      end

      def reminder_bodies(talent)
        rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]
        rows.to_a.pluck("body")
      end

      before do
        AgendaItem.create!(agenda: mine, name: "Morning Yoga", kind: :event,
          start_at: 5.hours.ago, end_at: 4.hours.ago, status: :confirmed)
        AgendaItem.create!(agenda: mine, name: "Tech Retro", kind: :event,
          start_at: 2.hours.from_now, end_at: 3.hours.from_now, status: :confirmed)
        FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
          body: "Check the plants.", fire_at: 2.hours.from_now,
          cancelled_at: 6.days.ago)
      end

      # "Did my yoga already happen?" and "is the plant check still on?" are
      # real questions, and an ordinary turn is where they get asked.
      it "leaves what already went, and switched-off reminders, out of the briefing only" do
        expect(titles(briefing)).not_to include("Morning Yoga")
        expect(titles(briefing)).to include("Tech Retro")
        expect(reminder_bodies(briefing)).not_to include("Check the plants.")
        expect(titles(talent)).to include("Morning Yoga")
        expect(reminder_bodies(talent)).to include("Check the plants.")
      end

      # A rung one-off is the only row in `upcoming_reminders` shaped like an
      # event, so it is kept but marked everywhere except a briefing.
      describe "a one-off that already rang" do
        let!(:rang) {
          FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
            body: "Whisper nap sound.", fire_at: 20.hours.ago,
            fired_at: 20.hours.ago)
        }

        it "is marked as history on an ordinary turn, and kept out of a briefing" do
          FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
            body: "Collect the parcel.", fire_at: 2.hours.from_now)
          rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]

          expect(rows.to_a.find { |r| r["body"] == "Whisper nap sound." }["status"]).to eq("already_rang")
          expect(reminder_bodies(briefing)).not_to include("Whisper nap sound.")
          expect(reminder_bodies(briefing)).to include("Collect the parcel.")
        end
      end
    end

    # Prod 4985: "Nothing's due today, so your morning looks pretty open for
    # now", on a day Chelsea logged three chore completions. `chores_due_today`
    # is the exceptions list — the daily rotation is deliberately not in it — so
    # empty means "nothing unusual", never "nothing to do", and the seed says so
    # in bold twice. Familiar::Oracle::Turn#without_empty_chore_note needs the
    # sentence to NAME chores and this one named nothing.
    describe "an empty due-today chore list" do
      def chore_rows(talent)
        JSON.parse(talent.call({ "sections" => ["chores_due_today"] }))
      end

      it "is not handed to a briefing at all, but still arrives on an ordinary turn" do
        expect(chore_rows(briefing)).not_to have_key("chores_due_today")
        expect(chore_rows(talent)).to have_key("chores_due_today")
      end

      it "leaves a list with something in it alone" do
        create(:chore, name: "Gutters", created_by_user: user, marked_due_at: Time.current)

        expect(chore_rows(briefing)["chores_due_today"].to_a.pluck("name")).to eq(["Gutters"])
      end
    end

    # Rocco, 2026-08-28: "We don't want Byte to include all of the every-day
    # reminders in the briefing as it fills it with extra text that's not
    # needed." The calendar half of the day has always been narrowed to the
    # exceptions; the reminder half never was, so the same standing nudges came
    # back every morning with a clock time on each.
    describe "the standing daily nudges" do
      # Mid-morning, because a briefing only sees TODAY's reminders now
      # (#without_other_days) and "7 hours from now" is tomorrow if the suite
      # happens to run in the evening.
      around { |example| travel_to(Time.utc(2026, 9, 4, 15, 0)) { example.run } }

      def reminder_bodies(talent)
        rows = JSON.parse(talent.call({ "sections" => ["upcoming_reminders"] }))["upcoming_reminders"]
        rows.to_a.pluck("body")
      end

      before do
        FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
          body: "Do Dishes.", fire_at: 4.hours.from_now,
          recurrence: { "freq" => "daily", "at" => "15:00" })
        FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
          body: "Stand up and stretch.", fire_at: 5.hours.from_now,
          recurrence: { "freq" => "weekdays", "at" => "11:00" })
        FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
          body: "Water the ferns.", fire_at: 6.hours.from_now,
          recurrence: { "freq" => "weekly", "at" => "18:00", "by_day" => ["sunday"] })
        FamiliarReminder.create!(user: user, conversation: convo, kind: :reminder,
          body: "Call the vet back.", fire_at: 7.hours.from_now)
      end

      # A weekly or monthly nudge is exactly the thing somebody doesn't have top
      # of mind, which is what makes it news. The narrowing is the briefing's,
      # not the person's.
      it "leaves daily and weekday nudges out of the briefing only" do
        expect(reminder_bodies(briefing)).not_to include("Do Dishes.", "Stand up and stretch.")
        expect(reminder_bodies(briefing)).to include("Water the ferns.", "Call the vet back.")
        expect(reminder_bodies(talent)).to include(
          "Do Dishes.", "Stand up and stretch.", "Water the ferns.", "Call the vet back."
        )
      end

      # A reminder's own prompt ringing at 9 with another daily nudge rung the
      # same minute: the reply did both jobs, then read out the day.
      it "leaves them out of a turn a reminder set off as well" do
        seeded = described_class.new(user, convo, seeded: true)

        expect(reminder_bodies(seeded)).not_to include("Do Dishes.", "Stand up and stretch.")
        expect(reminder_bodies(seeded)).to include("Water the ferns.", "Call the vet back.")
      end

      it "gives a turn none of a section it was told to leave out, asked for or not", :aggregate_failures do
        narrowed = described_class.new(user, convo, seeded: true, leave_out: %i[stashed_ideas upcoming_reminders])

        expect(JSON.parse(narrowed.call({ "sections" => ["stashed_ideas"] }))).not_to have_key("stashed_ideas")
        everything = JSON.parse(narrowed.call({ "sections" => [] }))
        expect(everything.keys).to include("chores_all")
        expect(everything.keys).not_to include("stashed_ideas", "upcoming_reminders")
      end
    end

    # Prod 3954: "a very open day ahead, with nothing pressing" at 8:30, with
    # two reminders due at 9:00 and one at 10:00. The seed said which reminders
    # to leave OUT and never said to go and get them, so a briefing that didn't
    # think to ask wrote the day without them.
    describe "reminders" do
      it "arrive on a briefing whether or not it asked, and are not forced on an ordinary turn" do
        expect(briefing_sections(["today_notable"])).to include("upcoming_reminders")
        expect(sections_returned(["today_notable"])).to eq(["today_notable"])
      end
    end

    # Asking about chores directly is a different thing entirely, and still
    # gets the whole list — the narrowing is the briefing's, not the person's.
    it "does not narrow an ordinary turn" do
      expect(sections_returned(["chores_pending_today"])).to include("chores_pending_today")

      enum = described_class.schema(user: user)
        .dig(:parameters, :properties, :sections, :items, :enum)
      expect(enum).to include(:chores_pending_today, :chores_all)
    end
  end
end
