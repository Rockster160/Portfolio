require "rails_helper"

# schedule_reminder runs on the spot - no checklist - and drops an activity
# receipt chip. move_reminder is how a reminder already set changes.
RSpec.describe "schedule_reminder talent" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }
  let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }
  let(:talent) { Familiar::Talents[:schedule_reminder] }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  # The way a turn's call arrives: through ProposalBuilder, receipt and all.
  def schedule(payload)
    Familiar::ProposalBuilder.create(
      user: user, message: msg,
      markers: [{ talent_name: :schedule_reminder, payload: payload, span: [0, 0] }]
    )
  end

  def confirm(payload)
    talent[:confirm].call(payload, ctx)
  end

  # Straight through confirm and execute, handing back what execute returns.
  def create!(payload)
    talent[:execute].call(payload.merge(confirm(payload)[:resolved]), ctx)
  end

  def chip
    convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
  end

  def last_reminder
    FamiliarReminder.where(user: user).last
  end

  describe "setting one" do
    it "creates the reminder and a receipt chip, and no checklist", :aggregate_failures do
      at = 2.hours.from_now.in_time_zone(user.timezone).iso8601

      result = nil
      expect {
        result = schedule(text: "check the oven", at: at)
      }.to change { FamiliarReminder.where(user: user).count }.by(1)

      expect(result[:action]).to be_nil
      expect(result[:auto_ran]).to be(true)
      expect(chip).to be_present
    end

    it "says how long until it fires, so the reply needs no clock arithmetic" do
      freeze_time
      result = create!(text: "get Chicken Crackers", at: 7.hours.from_now.in_time_zone(user.timezone).iso8601)

      expect(result[:fires_in]).to eq("7 hours")
    end

    # The detail line is parsed as `key: value`; a clock time's colon must not split.
    it "leaves the clock time in the chip's detail alone" do
      at = Time.current.in_time_zone(user.timezone).change(hour: 12, min: 30).advance(days: 1)

      schedule(text: "the interview", at: at.iso8601)

      expect(chip.metadata["detail"]).to include("12:30")
      expect(chip.metadata["detail"]).not_to include("12: 30")
    end

    it "phrases today, tomorrow and later days, dropping :00 on the hour", :aggregate_failures do
      evening = Time.current.in_time_zone(user.timezone).change(hour: 18, min: 1)
      on_hour = evening.change(min: 0)

      expect(ctx.friendly_future(evening)).to eq("at 6:01pm")
      expect(ctx.friendly_future(evening + 1.day)).to start_with("tomorrow at ")
      expect(ctx.friendly_future(evening + 3.days)).to match(/\Athis \w+ at /)
      expect(ctx.friendly_future(on_hour)).to eq("at 6pm")
    end
  end

  # A duplicate at the same minute is refused in code, not left to the model
  # reading upcoming_reminders.
  describe "one that's already set" do
    let(:at) { 2.hours.from_now.in_time_zone(user.timezone) }

    def existing!(text, when_at=at)
      FamiliarReminder.create!(user: user, conversation: convo, body: text, fire_at: when_at)
    end

    def set_at(text) = confirm({ text: text, at: at.iso8601 })

    it "refuses a second copy of the same thing at the same minute" do
      existing!("Write Doug's card")

      expect { set_at("Write Doug's card") }.to raise_error(/already set/i)
    end

    it "catches a reworded copy that still means the same thing" do
      existing!("Get your outfit and accessories sorted before your shower.")

      expect { set_at("Pick out your outfit") }.to raise_error(/already set/i)
    end

    it "lets two genuinely different reminders share a minute" do
      existing!("Take the meatloaf out")

      expect { set_at("Call mom") }.not_to raise_error
    end

    it "lets the same thing be set again at a different time" do
      existing!("Write Doug's card", at - 1.hour)

      expect { set_at("Write Doug's card") }.not_to raise_error
    end

    it "ignores one that's already been cancelled or fired" do
      existing!("Write Doug's card").update!(cancelled_at: Time.current)

      expect { set_at("Write Doug's card") }.not_to raise_error
    end

    # A recurring reminder's `fire_at` is its next fire, so the minute window
    # alone decides whether it clashes.
    def daily!(body, fire_at)
      FamiliarReminder.create!(
        user: user, conversation: convo, body: body,
        fire_at: fire_at, recurrence: { "kind" => "daily", "at" => fire_at.strftime("%H:%M") }
      )
    end

    it "doesn't compare against a recurring reminder due on another day" do
      daily!("Write Doug's card", at - 1.day)

      expect { set_at("Write Doug's card") }.not_to raise_error
    end

    it "does compare against one about to fire at that very minute" do
      daily!("Write Doug's card", at)

      expect { set_at("Write Doug's card") }.to raise_error(/already set/)
    end

    # Refusing something they have just asked for is the worse failure, so a
    # previously cancelled match does not block it.
    it "sets one that matches a reminder they had switched off" do
      FamiliarReminder.create!(
        user: user, conversation: convo, kind: :reminder,
        body: "Check the bamboo and water the plants.",
        fire_at: 1.day.ago, cancelled_at: 1.day.ago,
      )

      expect {
        schedule(text: "Water the plants and check the bamboo", at: at.iso8601)
      }.to change { FamiliarReminder.where(user: user, cancelled_at: nil).count }.by(1)
    end
  end

  # "Half an hour before any interview", "after my interview today": hung off
  # something upcoming rather than a clock time, so it follows the thing when
  # the thing moves.
  describe "anchored to what's coming up" do
    let(:agenda) { create(:agenda, user: user, name: "Mine") }
    let(:noon)   { Time.current.tomorrow.change(hour: 12, min: 0) }

    def interview!(start_at: noon)
      create(
        :agenda_item,
        agenda: agenda, name: "Interview: Bluestaq", kind: :event,
        start_at: start_at, end_at: start_at + 1.hour
      )
    end

    it "hangs a standing rule off the next one and keeps the expression" do
      interview!

      expect {
        schedule(text: "What Bluestaq is like and what to expect", anchor: "agenda:interview-30m", kind: "prompt")
      }.to change { FamiliarReminder.where(user: user).count }.by(1)

      reminder = last_reminder
      expect(reminder.fire_at).to be_within(1.second).of(noon - 30.minutes)
      expect(reminder.anchor).to eq("agenda:interview-30m")
      expect(reminder.kind).to eq("prompt")
      expect(reminder).to be_recurring
      # The key is the subscription.
      expect(Anchor.keys_for(user)).to include("agenda:interview")
    end

    it "pins one to a single item for an ask about today" do
      item = interview!

      schedule(text: "Start the laundry", anchor: "agenda:end[#{item.id}]+10m")

      reminder = last_reminder
      expect(reminder.fire_at).to be_within(1.second).of(noon + 1.hour + 10.minutes)
      expect(reminder).not_to be_recurring
    end

    it "parks a standing rule when there is nothing to hang it off yet" do
      schedule(text: "Read up on them", anchor: "agenda:interview-30m")

      reminder = last_reminder
      expect(reminder.anchor).to eq("agenda:interview-30m")
      expect(reminder.fire_at).to be_nil
    end

    it "tells the reply a parked rule is set for nothing yet" do
      parked = create!(text: "Meeting soon", anchor: "agenda:interview-2m")
      expect(parked[:waiting]).to include("NOTHING MATCHES")

      interview!
      AnchorFeeder.call(user)
      expect(create!(text: "Interview soon", anchor: "agenda:interview-5m")).not_to have_key(:waiting)
    end

    it "sets nothing when a pinned one names an occurrence that isn't there" do
      expect {
        schedule(text: "Read up on them", anchor: "agenda:interview[404]-30m")
      }.not_to(change { FamiliarReminder.where(user: user).count })
    end

    it "follows the interview when the interview moves" do
      item = interview!
      schedule(text: "Read up on them", anchor: "agenda:interview-30m")
      reminder = last_reminder

      item.update!(start_at: noon + 3.hours, end_at: noon + 4.hours)
      AnchorFeeder.call(user)

      expect(reminder.reload.fire_at).to be_within(1.second).of(noon + 2.hours + 30.minutes)
    end

    # There is no clock to edit, and a repeat editor over the top of an anchor
    # is an invitation to overwrite it.
    it "hands the reminders-list editor no time and no repeat rule", :aggregate_failures do
      interview!
      schedule(text: "Read up on them", anchor: "agenda:interview-30m")

      reminder = last_reminder
      row = Familiar::ReminderPresenter.rows(user, include_off: true).find { |r| r[:record_id] == reminder.id }
      expect(row[:at]).to be_nil
      expect(row[:anchored]).to be(true)
      expect(row[:freq]).to be_nil
      expect(row[:sublabel]).to be_present
    end

    it "is over rather than instantly due once the interview has been" do
      item = interview!
      schedule(text: "Read up on them", anchor: "agenda:interview[#{item.id}]-30m")
      reminder = last_reminder

      item.update!(start_at: 2.days.ago, end_at: 2.days.ago + 1.hour)
      AnchorFeeder.call(user)

      expect(reminder.reload.cancelled_at).to be_present
    end
  end

  # It stays the setter's row, and fires as a relay from them.
  describe "for someone else in the household" do
    let(:household) { create(:chore_household) }
    let(:chelsea)   { create(:user) }
    let(:soon)      { 10.minutes.from_now.in_time_zone(user.timezone) }

    before do
      [user, chelsea].each { |member|
        ChoreHouseholdMembership.create!(chore_household: household, user: member, role: :manager)
        member.update_column(:chore_household_id, household.id)
      }
    end

    it "records who it's for, on the setter's own row, and says so on the receipt", :aggregate_failures do
      schedule(text: "we need to remind mom about the puppy", at: soon.iso8601, notify: chelsea.first_name)

      reminder = last_reminder
      expect(reminder.notify_user_id).to eq(chelsea.id)
      # Still the setter's row, theirs to see and cancel.
      expect(reminder.user_id).to eq(user.id)
      expect(chip.body).to include(chelsea.first_name)
    end

    it "leaves an ordinary reminder, or one naming themselves, aimed at no one else", :aggregate_failures do
      schedule(text: "check the oven", at: soon.iso8601)
      expect(last_reminder.notify_user_id).to be_nil

      schedule(text: "check the stove", at: soon.iso8601, notify: "me")
      expect(last_reminder.notify_user_id).to be_nil
    end

    # Quietly falling back to the asker is the exact failure this argument
    # exists to prevent, so an unplaceable name is refused.
    it "refuses a name it can't place rather than defaulting to the asker" do
      expect { confirm({ text: "x", at: soon.iso8601, notify: "Blorp" }) }.to raise_error(/Blorp/)
    end

    # Two people can legitimately need the same nudge at the same minute.
    it "doesn't call a reminder for someone else a duplicate of one for themselves" do
      schedule(text: "leave for the airport", at: soon.iso8601)

      expect {
        schedule(text: "leave for the airport", at: soon.iso8601, notify: chelsea.first_name)
      }.to change(FamiliarReminder, :count).by(1)
    end

    it "shows on the panel row who it's going to" do
      FamiliarReminder.create!(
        user: user, conversation: convo, notify_user: chelsea,
        body: "remind mom about the puppy", fire_at: soon
      )

      row = Familiar::ReminderPresenter.rows(user).first
      expect(row[:sublabel]).to include(chelsea.first_name)
    end
  end

  # `stop_when` arms a one-shot lookout on the same condition machinery
  # `remind_when` runs on, which switches the repeating reminder off.
  #
  # `check` / `check_spell` are NOT this. Those decide whether one firing speaks,
  # so a print that finished leaves the reminder alive and asking again tomorrow.
  describe "that stops when something happens" do
    let(:user)    { User.me }
    let(:printer) { { repeat: "every:30-minutes:14:00", stop_when: :deploy } }

    before { allow(WebPushNotifications).to receive(:send_to_familiar) }

    def confirm(args) = super({ text: "Check the printer." }.merge(args))

    def create!(args) = super({ text: "Check the printer." }.merge(args))

    def receipt(args)
      talent[:receipt].call(create!(args), ctx)
    end

    def reminder_row
      Familiar::ReminderPresenter.rows(user).find { |r| r[:type] == :reminder }
    end

    describe "setting one" do
      # It genuinely runs round the clock, or an overnight print goes unchecked
      # from midnight until the hour it was set.
      it "arms a one-shot lookout that switches the reminder off, and repeats round the clock", :aggregate_failures do
        result  = create!(printer)
        lookout = Lookout.find(result[:stop_lookout_id])

        expect(lookout).to be_cancels
        expect(lookout.cancels_reminder_id).to eq(result[:reminder_id])
        expect(lookout).to be_one_shot
        expect(lookout.invoked_scope).to be_present
        expect(lookout.body).to be_present

        rec = FamiliarReminder.find(result[:reminder_id]).recurrence
        expect(rec["at"]).to eq("00:00")
        expect(rec["until_at"]).to eq("23:59")
      end

      # The read-back is what tells them they built the right thing: an
      # intraday rule as minutes, an event ending with no placeholder hour, and
      # the ending itself, since that is the part they'd want to correct.
      it "reads the rule and its ending back on the chip", :aggregate_failures do
        chip = receipt(printer)
        expect(chip).to include("every 30 min", "until a deploy finishes")
        expect(chip).not_to include("every day")
        expect(chip).not_to include("11:59")
        expect(chip).not_to match(/from .* to /)

        windowed = { repeat: "daily:14:00", every_minutes: 30, until_time: "16:00" }
        expect(receipt(windowed)).to include("from 2pm to 4pm")
        expect(receipt({ repeat: "daily:09:00" })).to include("every day at 9am")
      end

      it "leaves an ordinary repeat without a stopper" do
        result = create!({ repeat: "daily:09:00" })

        expect(result[:stop_lookout_id]).to be_nil
        expect(Lookout.where(user: user).count).to eq(0)
      end

      # A one-off already has an ending; a condition reaching into a feature
      # they don't have is gated the way remind_when gates it. Either way the
      # reminder they asked for still gets set.
      it "skips a stopper on a one-off or a feature they lack, but sets the reminder", :aggregate_failures do
        result = create!({ at: 2.hours.from_now.iso8601, stop_when: :deploy })
        expect(FamiliarReminder.find_by(id: result[:reminder_id])).to be_present
        expect(result[:stop_lookout_id]).to be_nil
        expect(result[:stop_failed]).to be_present

        allow(Familiar::Features).to receive(:gated_arg).and_return([:stop_when, :chores])
        result = create!(printer.merge(stop_when: :chore, stop_target: "Dishes"))
        expect(result[:stop_failed]).to be_present
        expect(FamiliarReminder.find_by(id: result[:reminder_id])).to be_present
      end
    end

    describe "when the thing happens" do
      # They're away from the app by definition, and the difference between "it
      # worked" and "it broke" is one pushed message.
      it "switches the reminder off for good, says so once, and pushes", :aggregate_failures do
        result   = create!(printer)
        lookout  = Lookout.find(result[:stop_lookout_id])
        reminder = FamiliarReminder.find(result[:reminder_id])

        expect { Familiar::LookoutMatcher.fire!(lookout) }.to change { convo.messages.count }.by(1)
        expect(reminder.reload.cancelled_at).to be_present
        expect(WebPushNotifications).to have_received(:send_to_familiar)

        expect { Familiar::LookoutMatcher.fire!(lookout.reload) }.not_to(change { convo.messages.count })
      end

      it "shrugs off a reminder that's already gone" do
        result  = create!(printer)
        lookout = Lookout.find(result[:stop_lookout_id])
        FamiliarReminder.find(result[:reminder_id]).destroy!

        expect { Familiar::LookoutMatcher.fire!(lookout) }.not_to raise_error
      end
    end

    describe "the half that works still happens" do
      # "Every 30 minutes" is the one shape with no hour in the sentence, and
      # there is nothing else it could have meant.
      it "starts a sub-day repeat now when no hour was named", :aggregate_failures do
        travel_to(ActiveSupport::TimeZone[user.timezone].parse("2026-08-20 14:07")) do
          reminder = FamiliarReminder.find(create!({ repeat: "every:30-minutes" })[:reminder_id])

          expect(reminder.recurrence["every_minutes"]).to eq(30)
          expect(reminder.recurrence["at"]).to eq("14:07")
        end
      end

      it "still demands an hour for the shapes that need one", :aggregate_failures do
        expect { confirm({ repeat: "weekly:mon" }) }.to raise_error(/unknown repeat spec/)
        expect { confirm({ repeat: "daily" }) }.to raise_error(/unknown repeat spec/)
      end

      # Raising would take the good half down with the bad half, and the reply must
      # not describe an ending that isn't there.
      it "sets the reminder even when the ending can't be built, and hands back why", :aggregate_failures do
        allow(Familiar::LookoutCondition).to receive(:resolve).and_raise("no attunement for that")

        result = create!(printer)

        expect(FamiliarReminder.find_by(id: result[:reminder_id])).to be_present
        expect(result[:stop_lookout_id]).to be_nil
        expect(result[:stop_failed]).to include("no attunement for that")
        expect(talent[:receipt].call(result, ctx)).not_to include("until a deploy finishes")
      end
    end

    describe "on the reminders list" do
      # The ending reads as an ending ("until"), not as another thing that
      # happens, and the stopper is part of the reminder's rule rather than a
      # row of its own.
      it "shows the ending on the reminder's own row, with no hour and no row for the stopper", :aggregate_failures do
        create!(printer)

        expect(Familiar::ReminderPresenter.rows(user).map { |r| r[:type] }).to eq([:reminder])
        expect(reminder_row[:sublabel]).to include("every 30 min")
        expect(reminder_row[:sublabel]).to end_with("until a deploy finishes")
        expect(reminder_row[:sublabel]).not_to include("when a deploy")
        expect(reminder_row[:sublabel]).not_to include("12:00 AM")
      end

      it "still names the hour on an ordinary repeat" do
        create!({ repeat: "daily:09:00" })

        expect(reminder_row[:sublabel]).to include("every day at 9am")
      end

      # Otherwise switching the stopper off leaves a repeat with nothing left to
      # end it, which is worse than either state on its own.
      it "goes when the reminder it ends is switched off, leaving other people's alone", :aggregate_failures do
        other = create!(printer)
        mine  = create!(printer)
        Lookout.find(other[:stop_lookout_id]).update!(user: create(:user))

        FamiliarReminder.find(mine[:reminder_id]).update!(cancelled_at: Time.current)

        expect(Lookout.find(mine[:stop_lookout_id]).cancelled_at).to be_present
        expect(Lookout.find(other[:stop_lookout_id]).cancelled_at).to be_nil
      end
    end

    # `LookoutCondition#human` is minted for the starting sense, and every ending in
    # the app renders through `until_phrase`.
    describe "the condition read as an ending" do
      it "turns the starting phrasing into an ending", :aggregate_failures do
        [
          ["when the print finishes", "until the print finishes"],
          ["whenever the dryer stops", "until the dryer stops"],
          ["once I get home", "until I get home"],
          ["after the deploy lands", "until the deploy lands"],
          ["the washer's done", "until the washer's done"],
          # A `when` in the middle of the sentence is left alone.
          ["when I get to the shop when it's open", "until I get to the shop when it's open"],
        ].each do |phrase, expected|
          expect(Familiar::LookoutCondition.until_phrase(phrase)).to eq(expected), phrase
        end
        expect(Familiar::LookoutCondition.until_phrase(nil)).to be_nil
        expect(Familiar::LookoutCondition.until_phrase("  ")).to be_nil
      end

      it "reads a real resolved condition as an ending" do
        resolved = Familiar::LookoutCondition.resolve({ when: :deploy }, ctx)

        expect(Familiar::LookoutCondition.until_phrase(resolved.human)).to start_with("until ")
      end
    end
  end

  # Conditions are validated HERE, on the way in, rather than at fire time. An
  # authoring mistake caught while the person is still in the conversation is a
  # sentence; caught at 9pm three weeks later its only symptom is a reminder that
  # quietly never came.
  describe "with a condition" do
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let!(:chore) {
      create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
    }

    before { user.update!(chore_household_id: household.id) }

    def confirm(payload) = super({ text: "Charge the village car" }.merge(payload))

    def create!(payload) = super({ text: "Charge the village car" }.merge(payload))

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

        card = confirm(repeat: "daily:21:00", check_spell: "Is The Car Plugged In")
        expect(card[:summary]).to include("Is The Car Plugged In")
        expect {
          confirm(repeat: "daily:21:00", check_spell: "Nothing By That Name")
        }.to raise_error(/no sigil matches/)
      end

      it "refuses a check that is more than one kind of check" do
        both = { repeat: "daily:21:00", check: :chore_completions, check_query: "x", check_spell: "y" }
        expect { confirm(both) }.to raise_error(/not more than one/)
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
        expect {
          confirm(every_minutes: 60, until_time: "23:00", at: 1.hour.from_now.iso8601)
        }.to raise_error(/repeat/)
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

  describe "move_reminder" do
    let(:talent) { Familiar::Talents[:move_reminder] }
    let(:at)     { 2.hours.from_now.in_time_zone(user.timezone) }
    let(:later)  { 4.hours.from_now.in_time_zone(user.timezone) }

    def existing!(text, when_at=at, recurrence: nil)
      FamiliarReminder.create!(
        user: user, conversation: convo, body: text, fire_at: when_at, recurrence: recurrence,
      )
    end

    def move(match, to, text: nil)
      payload  = { match: match, at: to.iso8601, text: text }.compact
      resolved = talent[:confirm].call(payload, ctx)[:resolved]
      Familiar::Talents.dispatch(talent, payload.merge(resolved), ctx)
    end

    it "moves the one that's already set, wording intact, instead of adding another" do
      reminder = existing!("Uncover the tomatoes")

      expect { move("tomatoes", later) }.not_to(change { FamiliarReminder.where(user: user).count })
      expect(reminder.reload.fire_at).to be_within(1.minute).of(later)
      expect(reminder.body).to eq("Uncover the tomatoes")
    end

    it "rewords it when they changed what it should say" do
      reminder = existing!("Uncover the tomatoes")

      move("tomatoes", later, text: "Shade the tomatoes")

      expect(reminder.reload.body).to eq("Shade the tomatoes")
    end

    # A daily 9am moved to 9:30 is still daily - the shape survives, only the
    # clock time changes.
    it "keeps a repeating reminder repeating" do
      reminder = existing!("Grab my Loops", recurrence: { "kind" => "daily", "at" => "07:54" })

      move("Loops", later)

      expect(reminder.reload.recurrence["kind"]).to eq("daily")
      expect(reminder.recurrence["at"]).to eq(later.strftime("%H:%M"))
    end

    it "finds it by id as well as by wording" do
      reminder = existing!("Check the dryer")

      move(reminder.id.to_s, later)

      expect(reminder.reload.fire_at).to be_within(1.minute).of(later)
    end

    it "says so rather than silently creating one when nothing matches" do
      expect { move("meatloaf", later) }.to raise_error(/no reminder/i)
    end

    it "refuses a time that's already gone by" do
      existing!("Check the dryer")

      expect { move("dryer", 1.hour.ago.in_time_zone(user.timezone)) }.to raise_error(/gone by/i)
    end

    it "ignores one that's been cancelled" do
      existing!("Check the dryer").update!(cancelled_at: Time.current)

      expect { move("dryer", later) }.to raise_error(/no reminder/i)
    end

    # A one-shot stamps `fired_at` and leaves `pending` the instant it lands,
    # which is exactly when someone says "send me that again tomorrow at 6".
    describe "snoozing one that just fired" do
      # A new fire_at on a terminal row would just sit there being skipped.
      it "re-arms it in place, clearing the fired stamp", :aggregate_failures do
        reminder = existing!("Create a gate for the stairs", 10.minutes.ago)
        reminder.update!(fired_at: 10.minutes.ago)

        expect { move("gate", later) }.not_to(change { FamiliarReminder.where(user: user).count })
        expect(reminder.reload.fire_at).to be_within(1.minute).of(later)
        expect(reminder.fired_at).to be_nil
        expect(FamiliarReminder.pending).to include(reminder)
      end

      it "leaves one that fired long ago alone" do
        existing!("Check the dryer", 2.days.ago).update!(fired_at: 2.days.ago)

        expect { move("dryer", later) }.to raise_error(/no reminder/i)
      end

      # A daily that went off this morning and a live one-off tonight can share
      # a word; the one still coming is what they mean.
      #
      # `last_fired_at` is stamped alongside `fired_at` here because
      # Familiar::ReminderFirer stamps both on a one-shot, and it is the exact row
      # the just-rang tie-break below has to NOT pick.
      it "prefers a still-pending match over a fired one" do
        fired = existing!("Water the tomatoes", 20.minutes.ago)
        fired.update!(fired_at: 20.minutes.ago, last_fired_at: 20.minutes.ago)
        live = existing!("Water the tomatoes tonight")

        move("tomatoes", later)

        expect(live.reload.fire_at).to be_within(1.minute).of(later)
        expect(fired.reload.fire_at).to be_within(1.minute).of(20.minutes.ago)
      end
    end

    # A recurring reminder never stamps `fired_at` - it stamps `last_fired_at`
    # and rolls `fire_at` forward - so the one that just rang is the one meant.
    describe "answering the one that just went off" do
      def daily!(text, at, last_fired: nil)
        reminder = FamiliarReminder.create!(
          user: user, conversation: convo, body: text, fire_at: at,
          recurrence: { "freq" => "daily", "at" => at.strftime("%H:%M") }
        )
        reminder.update!(last_fired_at: last_fired) if last_fired
        reminder
      end

      it "moves the one that rang, not the one whose next fire sorts first" do
        rang   = daily!("Do Dishes.", 23.hours.from_now, last_fired: 20.seconds.ago)
        other  = daily!("Do Dishes.", 5.hours.from_now)
        target = 30.minutes.from_now.in_time_zone(user.timezone)

        expect { move("Dishes", target) }.not_to(change { other.reload.fire_at })

        expect(rang.reload.recurrence["at"]).to eq(target.strftime("%H:%M"))
        expect(other.reload.recurrence["at"]).to eq(5.hours.from_now.strftime("%H:%M"))
      end

      # Nothing rang, so there is nothing to prefer and the old ordering stands.
      it "falls back to the soonest when neither has gone off recently" do
        soon = daily!("Do Dishes.", 5.hours.from_now)
        daily!("Do Dishes.", 23.hours.from_now)
        target = 30.minutes.from_now.in_time_zone(user.timezone)

        move("Dishes", target)

        expect(soon.reload.recurrence["at"]).to eq(target.strftime("%H:%M"))
      end

      # Well outside SNOOZE_WINDOW: that firing is history, not the thing
      # they're replying to.
      it "ignores one that rang yesterday" do
        daily!("Do Dishes.", 23.hours.from_now, last_fired: 20.hours.ago)
        soon   = daily!("Do Dishes.", 5.hours.from_now)
        target = 30.minutes.from_now.in_time_zone(user.timezone)

        move("Dishes", target)

        expect(soon.reload.recurrence["at"]).to eq(target.strftime("%H:%M"))
      end
    end
  end
end
