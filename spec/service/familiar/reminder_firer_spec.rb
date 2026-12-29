require "rails_helper"

# What a reminder DOES when it comes due. Most say something; some are an
# instruction and should carry it out instead of reading it back.
RSpec.describe Familiar::ReminderFirer do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(::Arcana).to receive(:invoke).and_return(true)
    user.update!(chore_household_id: household.id)
  }

  def remind!(text, **attrs)
    FamiliarReminder.create!(
      { user: user, conversation: convo, body: text, fire_at: 1.minute.from_now }.merge(attrs),
    )
  end

  def bodies
    convo.messages.where(direction: :inbound).order(:id).pluck(:body)
  end

  # The shape the Shower nudge is built out of: a rule about every occurrence of
  # a thing, a time that comes from the thing rather than from a clock, and a
  # state check so it stays quiet on a day it has already been done.
  #
  # The check looks for the DONE one and expects it to be absent, which is the
  # way round that works whether or not the occurrence exists as a row yet - a
  # repeat is a phantom until something touches it, and a phantom cannot be
  # found by a search.
  describe "a standing rule anchored to something that comes round" do
    let!(:agenda) { Agenda.create!(user: user, name: "Mine") }

    def shower!(completed: false)
      AgendaItem.create!(
        agenda: agenda, kind: :task, name: "Shower", start_at: 30.minutes.from_now,
        end_at: 45.minutes.from_now, completed_at: (Time.current if completed)
      )
    end

    def standing!
      Anchor.create!(user: user, key: "agenda:shower")
      AnchorFeeder.call(user)
      FamiliarReminder.create!(
        user: user, conversation: convo, body: "Time to shower!", anchor: "agenda:shower",
        condition: { find: :agenda_items, query: 'name:"Shower" is:complete is:today', expect: :missing }
      )
    end

    around { |example| travel_to(Time.current.change(hour: 12, min: 0)) { example.run } }

    it "says it when the time comes and nothing has been ticked off" do
      shower!
      described_class.fire!(standing!)

      expect(bodies.join).to include("Reminder: Time to shower!")
    end

    # Nothing is posted and nothing is pushed; the chip is what explains the
    # silence without breaking it.
    it "stays quiet on a day it has already been done", :aggregate_failures do
      shower!(completed: true)
      described_class.fire!(standing!)

      expect(bodies.join).not_to include("Reminder: Time to shower!")
      expect(WebPushNotifications).not_to have_received(:send_to_familiar)
    end

    # Going terminal here would retire the rule on its first firing, and nothing
    # would ever put it back.
    it "parks rather than finishing when there is no next one yet" do
      shower!
      reminder = standing!

      travel 31.minutes
      described_class.fire!(reminder)

      expect(reminder.reload.fire_at).to be_nil
      expect(reminder.fired_at).to be_nil
      expect(FamiliarReminder.pending).to include(reminder)
    end
  end

  # The briefing is pulled 30 minutes ahead of the day's first thing, so an
  # 8:30 event recomputes the 8:00 it just fired at; a past `fire_at` is due on
  # every tick, and today's own 8:30 slot would be a second briefing.
  describe "the Today briefing rolling forward" do
    let(:zone) { ActiveSupport::TimeZone[user.timezone.to_s] }
    let!(:agenda) { Agenda.create!(user: user, name: "Mine") }

    def briefing!(fire_at:)
      FamiliarReminder.create!(
        user: user, conversation: convo, body: "Today briefing", fire_at: fire_at,
        recurrence: { "freq" => "daily", "at" => "08:30" }, metadata: { "today_briefing" => true },
      )
    end

    def event!(at)
      AgendaItem.create!(agenda: agenda, kind: :event, name: "Focus", all_day: false,
        start_at: at, end_at: at + 1.hour)
    end

    it "lands tomorrow, not on a time that has already gone or later the same morning", :aggregate_failures do
      travel_to(zone.local(2026, 8, 21, 8, 0)) do
        event!(zone.local(2026, 8, 21, 8, 30))
        reminder = briefing!(fire_at: zone.local(2026, 8, 21, 8, 0))

        described_class.fire!(reminder)

        expect(reminder.reload.fire_at).to be > Time.current
        expect(reminder.fire_at.in_time_zone(zone).to_date).to eq(Date.new(2026, 8, 22))
      end
    end

    it "still moves tomorrow's earlier when tomorrow starts early" do
      travel_to(zone.local(2026, 8, 21, 8, 0)) do
        event!(zone.local(2026, 8, 22, 7, 30))
        reminder = briefing!(fire_at: zone.local(2026, 8, 21, 8, 0))

        described_class.fire!(reminder)

        expect(reminder.reload.fire_at.in_time_zone(zone).strftime("%m-%d %H:%M")).to eq("08-22 07:00")
      end
    end

    it "leaves an ordinary recurring reminder alone" do
      travel_to(zone.local(2026, 8, 21, 8, 0)) do
        reminder = FamiliarReminder.create!(
          user: user, conversation: convo, body: "water the tomatoes",
          fire_at: zone.local(2026, 8, 21, 8, 0), recurrence: { "freq" => "daily", "at" => "08:30" },
        )

        described_class.fire!(reminder)

        expect(reminder.reload.fire_at.in_time_zone(zone).strftime("%m-%d %H:%M")).to eq("08-21 08:30")
      end
    end
  end

  describe "an ordinary reminder" do
    # Someone with a day full of these reads the push title a dozen times, so
    # it is the words themselves.
    it "says it and pushes the words themselves", :aggregate_failures do
      described_class.fire!(remind!("take the trash out"))

      expect(bodies.last).to eq("Reminder: take the trash out")
      pushed = hash_including(title: "take the trash out")
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(pushed)
    end
  end

  # `kind` is picked once, by the model, and is invisible afterwards - so a
  # reminder meant to DO something arrives as a line of text and there's nowhere
  # to notice. This is decided when it fires instead.
  describe "a reminder that's really an instruction" do
    let!(:ritual) {
      Ritual.create!(
        user:  user,
        name:  "wind down",
        steps: [Ritual.step(:log_event, { name: "Wind down" })],
      )
    }

    it "runs the ritual it names, by any run-verb, rather than reading it out", :aggregate_failures do
      ["run my wind down ritual", "trigger wind down", "fire wind down", "start wind down"].each { |text|
        expect {
          described_class.fire!(remind!(text))
        }.to change { ActionEvent.where(user_id: user.id).count }.by(1)
      }
      expect(bodies).not_to include(a_string_starting_with("Reminder:"))
    end

    it "fires a spell by name and says which one" do
      Spell.create!(
        user: user, name: "Whisper Quiet", attunement: "whisper-quiet",
        code: "", enabled: true, familiar_enabled: true
      )

      described_class.fire!(remind!("run Whisper Quiet"))

      expect(::Arcana).to have_received(:invoke).with(user, :"whisper-quiet", {}, hash_including(auth: :familiar))
      expect(bodies.last).to include("Whisper Quiet")
    end

    # The narrow part, and the important one: a reminder is normally an
    # instruction to the PERSON, and those are imperative too.
    it "leaves an ordinary nudge alone even though it's phrased as an order" do
      described_class.fire!(remind!("take the trash out"))
      described_class.fire!(remind!("start the laundry"))

      expect(bodies).to all(start_with("Reminder:"))
    end

    # Resolved at fire time, so it degrades to a nudge instead of running
    # whatever is now closest to the name.
    it "goes back to being a nudge once the ritual is gone" do
      ritual.destroy!

      described_class.fire!(remind!("run my wind down ritual"))

      expect(bodies.last).to eq("Reminder: run my wind down ritual")
    end
  end

  # A dispatch can hang longer than the gap between sweeps, so the row rolls
  # forward before dispatching or the next sweep runs it again.
  describe "while the dispatch is still running" do
    let!(:spell) {
      Spell.create!(user: user, name: "Good Morning", attunement: "good-morning",
        code: "", enabled: true, familiar_enabled: true)
    }

    it "has already rolled forward, so the next sweep finds nothing due" do
      reminder = remind!("run Good Morning", recurrence: { "kind" => "daily", "at" => "05:45" })
      due_mid_dispatch = nil
      allow(::Arcana).to receive(:invoke) {
        due_mid_dispatch = FamiliarReminder.find(reminder.id).fire_at <= Time.current
        true
      }

      described_class.fire!(reminder)

      expect(due_mid_dispatch).to be(false)
    end

    # The cost of rolling first, stated so it stays deliberate: a dispatch that
    # blows up has already moved the row. It is reported rather than retried.
    it "reports a dispatch that raises instead of leaving the row due" do
      reminder = remind!("run Good Morning", recurrence: { "kind" => "daily", "at" => "05:45" })
      allow(::Arcana).to receive(:invoke).and_raise(Net::ReadTimeout)
      allow(Familiar::Errors).to receive(:report)

      described_class.fire!(reminder)

      expect(Familiar::Errors).to have_received(:report).with(hash_including(section: "reminder_firer.fire"))
      expect(reminder.reload.fire_at).to be > Time.current
    end
  end

  describe "the recurring kind" do
    it "rolls forward instead of going terminal" do
      reminder = remind!("feed the fish", recurrence: { "kind" => "daily", "at" => "09:00" })

      described_class.fire!(reminder)

      expect(reminder.reload.fired_at).to be_nil
      expect(reminder.last_fired_at).to be_present
    end
  end

  # A prompt reminder hands its text to a turn as the instruction, and a
  # standing one has to say it already repeats: its text often reads like a
  # request to set one up.
  describe "a prompt reminder" do
    def seed_for(reminder)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
      described_class.fire!(reminder)
      seed = nil
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt) { |**args| seed = args[:seed] }
      seed
    end

    it "tells the turn a standing one already repeats" do
      reminder = remind!(
        "Look up the forecast and tell them each day's weather.",
        kind:       :prompt,
        recurrence: { "freq" => "daily", "at" => "21:00" },
      )

      expect(seed_for(reminder)).to include("already comes every day at 9pm")
    end

    def left_out(reminder)
      handed = nil
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt) { |metadata:, **| handed = metadata }
      described_class.fire!(reminder)
      handed[:leave_out]
    end

    it "is kept from the held ideas and other reminders its words don't ask for", :aggregate_failures do
      daily = { kind: :prompt, recurrence: { "freq" => "daily", "at" => "09:00" } }

      countdown = remind!("Tell them how many days are left until Memorial Day.", **daily)
      expect(left_out(countdown)).to eq(%i[stashed_ideas upcoming_reminders])
      expect(left_out(remind!("Pick one of my stashed ideas.", **daily))).to eq(%i[upcoming_reminders])
      expect(left_out(remind!("Read me today's reminders.", **daily))).to eq(%i[stashed_ideas])
      expect(left_out(remind!("Check whether the package came.", kind: :prompt))).to be_nil
    end

    it "marks a standing one, so its turn sets nothing up", :aggregate_failures do
      handed = []
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt) { |metadata:, **| handed << metadata }
      described_class.fire!(remind!("Read the forecast.", kind: :prompt, recurrence: { "freq" => "daily", "at" => "21:00" }))
      described_class.fire!(remind!("Check whether the package came.", kind: :prompt))

      expect(handed.pluck(:standing)).to eq([true, nil])
    end

    it "hands a one-off its text alone" do
      reminder = remind!("Check whether the package came.", kind: :prompt)

      expect(seed_for(reminder)).to eq("Check whether the package came.")
    end
  end

  # Real replies only. A skip files a `familiar_activity` receipt, which is
  # deliberately not a message - it explains a silence without breaking it.
  def said
    convo.messages.where(direction: :inbound).reject { |m| m.metadata["kind"] == "familiar_activity" }.map(&:body)
  end

  describe "with a condition" do
    let(:tz) { ActiveSupport::TimeZone["America/Denver"] }
    let!(:chore) {
      create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
    }

    def condition(over = {})
      {
        "find"   => "chore_completions",
        "query"  => "name:\"Charge Villager Car\" is:today",
        "expect" => "missing",
      }.merge(over)
    end

    def reminder!(**attrs)
      remind!("Charge the village car", fire_at: 1.minute.ago, **attrs)
    end

    def completed!(at: Time.current)
      ChoreCompletion.create!(chore: chore, user: user, completed_at: at, day_key: ChoreDay.current(user, at: at))
    end

    describe "a condition at fire time" do
      it "delivers while the chore is still outstanding, with no skip mark or receipt", :aggregate_failures do
        rem = reminder!(condition: condition)

        described_class.fire!(rem)

        expect(said.join).to include("Charge the village car")
        expect(rem.reload.metadata["last_skipped_at"]).to be_nil
        kinds = convo.messages.where(direction: :inbound).map { |m| m.metadata["kind"] }
        expect(kinds).not_to include("familiar_activity")
      end

      # Skipping is not the same as never being due: the row still moves, and a
      # `familiar_activity` chip (dropped by unread count and push) explains the
      # silence without breaking it.
      it "says nothing once the chore is done, but records it came due and leaves a receipt", :aggregate_failures do
        completed!
        rem = reminder!(condition: condition)

        described_class.fire!(rem)

        expect(said).to be_empty
        expect(rem.reload.fired_at).to be_present
        expect(rem.metadata["last_skipped_at"]).to be_present

        chip = convo.messages.where(direction: :inbound).last
        expect(chip.metadata["kind"]).to eq("familiar_activity")
        expect(chip.metadata["ok"]).to be(false)
      end

      it "carries on exactly as before when there's no condition" do
        described_class.fire!(reminder!)

        expect(said.join).to include("Charge the village car")
      end

      # Skipping tonight is not skipping every night.
      it "rolls a recurring one forward rather than ending it" do
        completed!
        rem = reminder!(condition: condition, recurrence: { "freq" => "daily", "at" => "21:00" })

        described_class.fire!(rem)

        expect(rem.reload.fired_at).to be_nil
        expect(rem.fire_at).to be > Time.current
      end

      # A needless nudge is noise; a silently vanished one is worse.
      it "delivers anyway when the condition can't be evaluated" do
        allow(Familiar::Errors).to receive(:report)

        described_class.fire!(reminder!(condition: condition("find" => "nonsense")))

        expect(said.join).to include("Charge the village car")
        expect(Familiar::Errors).to have_received(:report)
      end

      # The condition gates the whole fire path, not just the text one.
      it "holds back a reminder that would have RUN something" do
        ritual = Ritual.create!(
          user: user, name: "car charge",
          steps: [Ritual.step(:mac_command, { command: "dark_monitors" })],
        )
        completed!

        described_class.fire!(reminder!(body: "run car charge", condition: condition))

        expect(ritual.reload.run_count).to eq(0)
      end
    end

    # Recurrence is date-only and shared with the calendar (plus a JS port with a
    # parity spec), so the sub-daily half lives on the reminder: Recurrence still
    # says WHICH DAYS, this says which times within them.
    describe "repeating within a day" do
      def hourly_window
        { "freq" => "daily", "at" => "21:00", "until_at" => "23:00", "every_minutes" => 60 }
      end

      # `created_at` is where a recurrence counts from when the rule names no
      # start of its own, so it is pinned to the dates asserted below.
      def dated!(**attrs)
        reminder!(created_at: tz.parse("2026-08-12 08:00"), **attrs)
      end

      it "walks 9, 10, 11 and then stops for the night" do
        rem = dated!(recurrence: hourly_window)

        fires = []
        at = tz.parse("2026-08-12 20:00")
        4.times do
          at = rem.next_fire_at(from: at)
          fires << at.in_time_zone(tz).strftime("%-m/%-d %-I:%M %p")
        end

        expect(fires).to eq(["8/12 9:00 PM", "8/12 10:00 PM", "8/12 11:00 PM", "8/13 9:00 PM"])
        expect(rem.intraday?).to be(true)
      end

      it "leaves an ordinary daily reminder firing once" do
        rem = dated!(recurrence: { "freq" => "daily", "at" => "21:00" })

        first  = rem.next_fire_at(from: tz.parse("2026-08-12 20:00"))
        second = rem.next_fire_at(from: first)

        expect(second.to_date).to eq(first.to_date + 1)
        expect(rem.intraday?).to be(false)
      end

      # A step of zero never advances, and this runs inside the every-minute
      # sweep. Floored rather than rejected so a bad rule still terminates.
      it "refuses to build a window that never advances" do
        rem = dated!(recurrence: hourly_window.merge("every_minutes" => 0))

        expect(rem.slots_on(tz.parse("2026-08-12").to_date, tz).length).to be <= FamiliarReminder::MAX_INTRADAY_SLOTS
      end

      it "combines with the day pattern rather than replacing it" do
        rem = dated!(recurrence: hourly_window.merge("freq" => "weekly", "by_day" => ["sat"]))

        first = rem.next_fire_at(from: tz.parse("2026-08-12 20:00")) # a Wednesday
        expect(first.in_time_zone(tz).strftime("%A %-I:%M %p")).to eq("Saturday 9:00 PM")

        second = rem.next_fire_at(from: first)
        expect(second.in_time_zone(tz).strftime("%A %-I:%M %p")).to eq("Saturday 10:00 PM")
      end

      # An end date, so tonight's window doesn't come back tomorrow.
      it "stops for good at the until date" do
        rem = dated!(recurrence: hourly_window.merge("until_on" => "2026-08-12"))

        last = rem.next_fire_at(from: tz.parse("2026-08-12 22:30"))
        expect(last.in_time_zone(tz).hour).to eq(23)
        expect(rem.next_fire_at(from: last)).to be_nil
      end
    end
  end

  # Aimed at someone else in the household, a reminder is a message from the
  # person who set it, just one that leaves later.
  describe "a reminder set for someone else" do
    let(:chelsea) { create(:user) }
    let!(:hers)   { chelsea.conversations.create!(mode: :familiar, name: "Moss", last_message_at: Time.current) }

    before do
      ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :manager)
      chelsea.update_column(:chore_household_id, household.id)
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
    end

    # Bridged like message_partner, leaving the setter the copy that says it went.
    it "reaches her as a relay from him, in her thread, with his copy, and closes the reminder", :aggregate_failures do
      reminder = remind!("we need to remind mom about the puppy", notify_user: chelsea, fire_at: 1.minute.ago)
      described_class.fire!(reminder)

      relay = FamiliarRelay.last
      expect(relay).to have_attributes(from_user: user, to_user: chelsea, status: "delivered")
      expect(relay.body).to eq("we need to remind mom about the puppy")

      hers_copy = chelsea.messages.where("metadata->>'kind' = 'familiar_relay'").last
      expect(hers_copy.conversation).to eq(hers)
      expect(hers_copy.body).to eq("we need to remind mom about the puppy")
      expect(hers_copy.metadata.dig("relay_peer", "name")).to be_present

      copy = user.messages.where("metadata->>'source' = 'relay_copy'").last
      expect(copy.body).to eq("we need to remind mom about the puppy")
      expect(reminder.reload.fired_at).to be_present
    end

    it "delivers to the asker as usual when it's their own" do
      reminder = remind!("check the oven", fire_at: 1.minute.ago)

      expect { described_class.fire!(reminder) }.not_to change(FamiliarRelay, :count)
      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).with(hash_including(user: user))
    end
  end
end
