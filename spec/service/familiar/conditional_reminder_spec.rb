require "rails_helper"

RSpec.describe "Familiar conditional reminders" do
  # What a reminder does with a condition at fire time, and the intraday window
  # that makes several same-evening reminders one row.
  describe "what fires" do
    let(:user)       { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }
    let!(:chore) {
      create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
    }
    let(:tz) { ActiveSupport::TimeZone["America/Denver"] }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      user.update!(chore_household_id: household.id)
    end

    def condition(over = {})
      { "find" => "chore_completions", "query" => "name:\"Charge Villager Car\" is:today", "expect" => "missing" }.merge(over)
    end

    def reminder!(**attrs)
      FamiliarReminder.create!(
        user: user, conversation: convo, body: "Charge the village car",
        fire_at: 1.minute.ago, **attrs
      )
    end

    # Real replies only. A skip files a `familiar_activity` receipt, which is
    # deliberately not a message — it explains a silence without breaking it.
    def said
      convo.messages.where(direction: :inbound).reject { |m| m.metadata["kind"] == "familiar_activity" }.map(&:body)
    end

    def completed!(at: Time.current)
      ChoreCompletion.create!(chore: chore, user: user, completed_at: at, day_key: ChoreDay.current(user, at: at))
    end

    describe "a condition at fire time" do
      it "delivers while the chore is still outstanding, with no skip mark or receipt", :aggregate_failures do
        rem = reminder!(condition: condition)

        Familiar::ReminderFirer.fire!(rem)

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

        Familiar::ReminderFirer.fire!(rem)

        expect(said).to be_empty
        expect(rem.reload.fired_at).to be_present
        expect(rem.metadata["last_skipped_at"]).to be_present

        chip = convo.messages.where(direction: :inbound).last
        expect(chip.metadata["kind"]).to eq("familiar_activity")
        expect(chip.metadata["ok"]).to be(false)
      end

      it "carries on exactly as before when there's no condition" do
        Familiar::ReminderFirer.fire!(reminder!)

        expect(said.join).to include("Charge the village car")
      end

      # Skipping tonight is not skipping every night.
      it "rolls a recurring one forward rather than ending it" do
        completed!
        rem = reminder!(condition: condition, recurrence: { "freq" => "daily", "at" => "21:00" })

        Familiar::ReminderFirer.fire!(rem)

        expect(rem.reload.fired_at).to be_nil
        expect(rem.fire_at).to be > Time.current
      end

      # A needless nudge is noise; a silently vanished one is worse.
      it "delivers anyway when the condition can't be evaluated" do
        allow(Familiar::Errors).to receive(:report)

        Familiar::ReminderFirer.fire!(reminder!(condition: condition("find" => "nonsense")))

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

        Familiar::ReminderFirer.fire!(reminder!(body: "run car charge", condition: condition))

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

  # Conditions are validated HERE, on the way in, rather than at fire time. An
  # authoring mistake caught while the person is still in the conversation is a
  # sentence; caught at 9pm three weeks later its only symptom is a reminder that
  # quietly never came.
  describe "setting one" do
    let(:user)       { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }
    let!(:chore) {
      create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
    }
    let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }
    let(:talent) { Familiar::Talents[:schedule_reminder] }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      user.update!(chore_household_id: household.id)
    end

    def confirm(payload)
      talent[:confirm].call({ text: "Charge the village car" }.merge(payload), ctx)
    end

    def create!(payload)
      resolved = confirm(payload)[:resolved]
      talent[:execute].call({ text: "Charge the village car" }.merge(payload).merge(resolved), ctx)
    end

    # Due all day, so no offset is the day turning over at 4am.
    it "sends back a chore anchor with no hour on it" do
      %w[chore:charge_villager_car chore:charge_villager_car+0h].each { |anchor|
        expect { confirm(anchor: anchor) }.to raise_error(/4am/), anchor
      }
    end

    describe "the condition" do
      let(:checked) {
        {
          repeat:       "daily:21:00",
          check:        :chore_completions,
          check_query:  %q{name:"Charge Villager Car" is:today},
          check_expect: :missing,
        }
      }

      it "stores it on the reminder" do
        result = create!(checked)

        expect(FamiliarReminder.find(result[:reminder_id]).condition).to eq(
          "find"   => "chore_completions",
          "query"  => %q{name:"Charge Villager Car" is:today},
          "kind"   => "search",
          "expect" => "missing",
        )
      end

      it "refuses a check with nothing to search for" do
        expect { confirm(checked.merge(check_query: nil)) }.to raise_error(/needs a query/)
      end

      # Validated by actually RUNNING it once here, so a query that blows up in
      # SQL does so in the conversation rather than three weeks later at 9pm.
      it "runs the query once before agreeing to store it" do
        allow(ScheduleCondition).to receive(:met?).and_call_original

        confirm(checked)

        expect(ScheduleCondition).to have_received(:met?)
      end

      # Worth pinning because it is NOT an error and reads like one. The query
      # syntax treats an unrecognised field as free text everywhere in this app
      # (see ApplicationRecord.node_sql), so a typo'd `chore:` narrows to a text
      # search rather than raising - the condition still evaluates, it just
      # answers a looser question than intended.
      it "takes an unknown field as free text, the way every other search does" do
        expect { confirm(checked.merge(check_query: "wat:nonsense")) }.not_to raise_error
      end

      it "leaves an unchecked reminder with no condition at all" do
        result = create!(repeat: "daily:21:00")

        expect(FamiliarReminder.find(result[:reminder_id]).condition).to be_nil
      end
    end

    # The search sets can only ever cover rows in this app. A Sigil is
    # whatever the person wired — a sensor, a device, an API, a calculation.
    describe "gating on one of their own spells" do
      # A real row rather than a stub, because what makes a spell reachable here is
      # three scopes agreeing (`accessible_spells`, `familiar_visible`, `sigils`)
      # and a double would assert nothing about that.
      let!(:spell) {
        Spell.create!(
          user: user, name: "Is The Car Plugged In", familiar_enabled: true,
          attunement: "sigil()", code: "",
        )
      }

      it "stores the spell name rather than a resolved id" do
        result = create!(repeat: "daily:21:00", check_spell: "Is The Car Plugged In", check_expect: :falsy)

        expect(FamiliarReminder.find(result[:reminder_id]).condition).to include(
          "kind" => "arcana", "spell" => "Is The Car Plugged In", "expect" => "falsy",
        )
      end

      # The name is checked at authoring time, but the sigil itself is NOT
      # run: asking one isn't free.
      it "names the spell on the card without running it, and refuses one that resolves to nothing" do
        expect_any_instance_of(Spell).not_to receive(:execute)

        expect(confirm(repeat: "daily:21:00", check_spell: "Is The Car Plugged In")[:summary])
          .to include("Is The Car Plugged In")
        expect { confirm(repeat: "daily:21:00", check_spell: "Nothing By That Name") }
          .to raise_error(/no sigil matches/)
      end

      it "refuses a check that is more than one kind of check" do
        expect { confirm(repeat: "daily:21:00", check: :chore_completions, check_query: "x", check_spell: "y") }
          .to raise_error(/not more than one/)
      end
    end

    describe "the intraday window" do
      let(:hourly) { { repeat: "daily:21:00", every_minutes: 60, until_time: "23:00" } }

      it "is one reminder covering 9, 10 and 11" do
        result = create!(hourly)
        reminder = FamiliarReminder.find(result[:reminder_id])

        expect(FamiliarReminder.where(user_id: user.id).count).to eq(1)
        expect(reminder.recurrence["every_minutes"]).to eq(60)
        expect(reminder.recurrence["until_at"]).to eq("23:00")
      end

      # `at` is where the window starts, and that's the repeat spec's to give.
      it "refuses a window with no repeat, half a window, one that ends before it starts, or an unreadable time" do
        expect { confirm(every_minutes: 60, until_time: "23:00", at: 1.hour.from_now.iso8601) }
          .to raise_error(/repeat/)
        expect { confirm(repeat: "daily:21:00", every_minutes: 60) }.to raise_error(/go together/)
        expect { confirm(repeat: "daily:21:00", until_time: "23:00") }.to raise_error(/go together/)
        expect { confirm(hourly.merge(until_time: "19:00")) }.to raise_error(/not after/)
        expect { confirm(hourly.merge(until_time: "elevenish")) }.to raise_error(/HH:MM/)
      end

      describe "reached by the short spelling" do
        it "builds the same window off the repeat spec alone, coming due every half hour" do
          result   = create!(repeat: "every:30-minutes:14:00")
          reminder = FamiliarReminder.find(result[:reminder_id])
          zone     = ActiveSupport::TimeZone[user.timezone]

          expect(reminder.recurrence["every_minutes"]).to eq(30)
          expect(reminder.recurrence["at"]).to eq("14:00")
          expect(reminder).to be_intraday

          slots = reminder.send(:slots_on, Date.new(2026, 3, 3), zone)
          expect(slots.first.strftime("%H:%M")).to eq("14:00")
          expect(slots[1].strftime("%H:%M")).to eq("14:30")
          expect(slots.last.strftime("%H:%M")).to eq("23:30")
        end

        # An explicit stopping hour is theirs, not the end of the day.
        it "lets a named stopping hour win" do
          result   = create!(repeat: "every:30-minutes:14:00", every_minutes: 30, until_time: "16:00")
          reminder = FamiliarReminder.find(result[:reminder_id])

          expect(reminder.recurrence["until_at"]).to eq("16:00")
        end
      end
    end

    # One row, conditional, that stops for the night on its own.
    it "builds the reminder that should have been set in the first place" do
      result = create!(
        repeat:        "daily:21:00",
        every_minutes: 60,
        until_time:    "23:00",
        until:         Date.current.iso8601,
        check:         :chore_completions,
        check_query:   %q{name:"Charge Villager Car" is:today},
        check_expect:  :missing,
      )
      reminder = FamiliarReminder.find(result[:reminder_id])

      expect(reminder.intraday?).to be(true)
      expect(reminder.conditional?).to be(true)
      expect(reminder.recurrence["until_on"]).to eq(Date.current.iso8601)
    end
  end
end
