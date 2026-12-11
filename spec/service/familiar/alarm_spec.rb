require "rails_helper"

RSpec.describe "Familiar alarms" do
  # An alarm is a lookout that RINGS, as opposed to one that posts a line.
  describe "alarms" do
    let(:user) { create(:user) }
    # A real spell attuned to the scope is what makes it watchable at all
    # (Arcana::AttunementMatch#wired_scopes) — the house sensors appear nowhere else.
    let!(:hass_spell) {
      Spell.create!(
        user: user, name: "Hass Triggers", attunement: "hass-trigger",
        code: "", enabled: true, familiar_enabled: true
      )
    }
    let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

    # An alarm's countdown is one second long and the suite runs Sidekiq inline,
    # so without this the fire worker goes off mid-example.
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      Rails.cache.delete("arcana:wired_scopes:#{user.id}")
      TimerFireWorker.clear
    end

    def run(payload, talent: :alarm)
      markers = [{ talent_name: talent, payload: payload, span: [0, 0] }]
      Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
    end

    def washer(**extra)
      {
        label:       "Washer's done",
        when:        "custom",
        attunement:  "hass-trigger:device_name::Washer type::stop",
        when_phrase: "when the washer stops",
        **extra,
      }
    end

    # The shape of what Home Assistant posts when the washer stops.
    def washer_stopped
      {
        "type"        => "stop",
        "battery"     => "100.0",
        "device_name" => "Washer",
        "entity_id"   => "input_boolean.washer_running",
      }
    end

    def last_said
      convo.messages.where(direction: :inbound).order(:created_at).last
    end

    # A clock time and a duration need no lookout at all — the countdown IS the
    # alarm. What makes it one rather than a timer is the flag.
    describe "on the clock" do
      it "sets a flagged countdown, stoppable like any timer, that goes off saying what it was for", :aggregate_failures do
        expect { run({ label: "Wake up", seconds: 1200 }) }.not_to change(Lookout, :count)

        timer = user.timers.order(:id).last
        expect(timer.name).to eq("Wake up")
        expect(timer.duration_ms).to eq(1_200_000)
        expect(Familiar::Alarms.alarm?(timer)).to be(true)
        expect(Familiar::Timers.familiar_timer?(user, timer)).to be(true)
        expect(Familiar::Timers.live_for(user)).to include(timer)

        Familiar::Timers.on_fired(timer)

        expect(last_said.body).to include("Wake up")
        expect(last_said.metadata["source"]).to eq("alarm")
      end

      # The message that asked came in a minute ago; a duration measured from
      # `now` would ring a minute early.
      it "measures a wall-clock moment to the moment, not from when the turn finished" do
        at = 90.minutes.from_now
        convo.messages.where(direction: :outbound).delete_all
        convo.messages.create!(
          user: user, direction: :outbound, state: :delivered,
          body: "alarm at 9", created_at: 1.minute.ago
        )

        run({ label: "Nine", at: at.iso8601 })

        expect(user.timers.order(:id).last.end_at).to be_within(2.seconds).of(at)
      end

      it "refuses a past time, one past a countdown's reach, a time AND a condition, or neither" do
        [
          { label: "Too late", at: 5.minutes.ago.iso8601 },
          { label: "Next week", at: 3.days.from_now.iso8601 },
          washer(seconds: 60),
          { label: "When?" },
        ].each { |payload|
          expect { run(payload) }.not_to(change { [user.timers.count, Lookout.count] }, payload.inspect)
        }
      end
    end

    describe "setting one" do
      it "makes a one-shot alarm lookout carrying what it's for, with the attunement on the chip" do
        expect { run(washer) }.to change(Lookout, :count).by(1)

        lookout = Lookout.last
        expect(lookout.kind).to eq("alarm")
        expect(lookout).to be_alarm
        expect(lookout.body).to eq("Washer's done")
        expect(lookout.invoked_scope).to eq("hass-trigger")
        expect(lookout.one_shot).to be(true)

        chip = convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
        expect(chip.body).to include("hass-trigger:device_name::Washer type::stop")
        expect(Familiar::Context.send(:active_lookouts, convo).first[:does]).to eq("sounds an alarm")
      end

      it "stays armed when they want it every time, and stops on its own when bounded" do
        run(washer(repeat: true, expires: "today"))

        expect(Lookout.last.one_shot).to be(false)
        expect(Lookout.last.metadata["human_when"]).to eq("every time the washer stops")
        expect(Lookout.last.expires_at).to be_present
      end

      it "refuses an attunement that could never fire, or none at all, rather than saving a silent alarm" do
        expect {
          run(washer(attunement: "definitelynotascope:action:stop", when_phrase: "when the thing stops"))
          run(washer(attunement: nil))
        }.not_to change(Lookout, :count)
      end
    end

    describe "when the condition happens" do
      let!(:lookout) {
        run(washer)
        Lookout.last
      }

      it "starts a countdown named and flagged as the alarm, and says nothing yet", :aggregate_failures do
        expect { Familiar::LookoutMatcher.fire!(lookout, washer_stopped) }.to change { user.timers.count }.by(1)

        timer = user.timers.order(:id).last
        expect(convo.messages.where("metadata->>'source' = 'lookout'")).to be_empty
        expect(timer.name).to eq("Washer's done")
        expect(Familiar::Alarms.alarm?(timer)).to be(true)
      end

      it "fires off the real invocations, and not on the washer starting or a different appliance" do
        expect {
          Familiar::LookoutMatcher.dispatch(user, "hass-trigger", washer_stopped.merge("type" => "start"))
          Familiar::LookoutMatcher.dispatch(user, "hass-trigger", washer_stopped.merge("device_name" => "Dryer"))
        }.not_to(change { user.timers.count })

        expect {
          Familiar::LookoutMatcher.dispatch(user, "hass-trigger", washer_stopped)
        }.to change { user.timers.count }.by(1)
      end
    end

    describe "when it goes off" do
      it "says the thing it was set for, and pushes" do
        run(washer)
        Familiar::LookoutMatcher.fire!(Lookout.last, washer_stopped)

        Familiar::Timers.on_fired(user.timers.order(:id).last)

        expect(last_said.body).to include("Washer's done")
        expect(last_said.metadata["source"]).to eq("alarm")
        expect(WebPushNotifications).to have_received(:send_to_familiar)
      end

      it "leaves an ordinary timer as a timer" do
        plain = Familiar::Timers.create!(user: user, seconds: 60, label: "Pasta")

        Familiar::Timers.on_fired(plain)

        expect(last_said.body).to include("Pasta")
        expect(last_said.metadata["source"]).to eq("timer")
      end
    end

    describe "aimed at a hearth" do
      let!(:bloom) {
        user.conversations.create!(
          mode:            :familiar,
          name:            "Chore Hearth",
          familiar_theme:  :bloom,
          last_message_at: Time.current,
          metadata:        { "hearth" => true, "chore_tags" => ["Chores"] },
        )
      }

      def yell_on(hearth)
        Familiar::HearthYell.wire(hearth.reload).first
      end

      it "counts down on that hearth without ringing anything, then the pet yells it with the cry repeating", :aggregate_failures do
        run({ label: "✂️ Trim Kitty's nails", seconds: 1200, hearth: bloom.familiar_name })

        timer = user.timers.order(:id).last
        expect(Familiar::Alarms.alarm?(timer)).to be(false)
        expect(Familiar::Timers.wait?(timer)).to be(true)
        expect(Familiar::Timers.hearth_id(timer)).to eq(bloom.id)
        expect(Familiar::Timers.live_for_hearth(bloom)).to include(timer)

        Familiar::Timers.on_fired(timer)

        expect(yell_on(bloom)).to include(
          "body" => "Trim Kitty's nails", "icon" => "✂️", "repeat" => true, "key" => "alarm:#{timer.id}",
        )
        expect(yell_on(bloom)["sound"]).to be_present
        expect(timer.reload.archived_at).to be_present
        expect(last_said.body).to include("Trim Kitty's nails")
        expect(WebPushNotifications).not_to have_received(:send_to_familiar)
      end

      it "plays the cry once, or not at all, when set to" do
        run({ label: "Once", seconds: 60, hearth: "Chore Hearth", hearth_sound: "once" })
        Familiar::Timers.on_fired(user.timers.order(:id).last)
        expect(yell_on(bloom)).to include("body" => "Once").and(satisfy { |y| y["sound"].present? && !y.key?("repeat") })

        run({ label: "Hush", seconds: 60, hearth: "Chore Hearth", hearth_sound: "silent" })
        Familiar::Timers.on_fired(user.timers.order(:id).last)
        expect(yell_on(bloom)).to include("body" => "Hush").and(satisfy { |y| !y.key?("sound") })
      end

      it "pushes to the phone only when asked" do
        run({ label: "Tell me too", seconds: 60, hearth: "Chore Hearth", push: true })
        Familiar::Timers.on_fired(user.timers.order(:id).last)

        expect(WebPushNotifications).to have_received(:send_to_familiar)
      end

      it "yells when a condition trips, with no countdown in between", :aggregate_failures do
        run(washer(hearth: "Chore Hearth"))
        lookout = Lookout.last
        expect(Familiar::Alarms.hearth?(lookout)).to be(true)

        expect { Familiar::LookoutMatcher.fire!(lookout, washer_stopped) }.not_to(change { user.timers.count })

        expect(yell_on(bloom)).to include("body" => "Washer's done", "key" => "alarm:lookout:#{lookout.id}")
      end

      it "stops yelling when the pet is tapped" do
        run({ label: "Trim nails", seconds: 60, hearth: "Chore Hearth" })
        Familiar::Timers.on_fired(user.timers.order(:id).last)

        Familiar::Pat.call(bloom.reload)

        expect(Familiar::HearthYell.wire(bloom.reload)).to be_empty
      end

      it "refuses a hearth that isn't there, naming the ones that are" do
        expect {
          run({ label: "Nope", seconds: 60, hearth: "Garage" })
        }.not_to(change { user.timers.count })
      end
    end

    # remind_when and alarm resolve conditions through the same code so an
    # arrival lookout and an arrival alarm can't disagree.
    it "resolves a condition the same way remind_when does" do
      run(washer)
      alarm_lookout = Lookout.last

      run({ text: "put it away", when: "custom", attunement: washer[:attunement], when_phrase: "when the washer stops" }, talent: :remind_when)
      reminder = Lookout.last

      expect(alarm_lookout.invoked_scope).to eq(reminder.invoked_scope)
      expect(alarm_lookout.attunement).to eq(reminder.attunement)
      expect(alarm_lookout.kind).to eq("alarm")
      expect(reminder.kind).to eq("prompt")
    end
  end

  # Typing "alarm" rings one. No model turn, no tool call, no waiting.
  describe "the fast path" do
    let(:user) { User.me }
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
      convo.update_columns(familiar_theme: "byte")
    end

    def say!(body)
      MessageIntake.call(user: user, conversation: convo, body: body)
    end

    def alarms
      Timer.where(user_id: user.id).select { |t| Familiar::Alarms.alarm?(t) }
    end

    def chips
      convo.messages.where(direction: :inbound).select { |m| m.metadata["kind"] == "familiar_activity" }
    end

    # The chip is the only line this produces: it pushes, and the countdown is
    # flagged `quick` so landing doesn't announce it a second time.
    it "rings a quick alarm on the bare word without the model, keeping their bubble and saying it once", :aggregate_failures do
      message = say!("alarm")

      expect(message.body).to eq("alarm")
      expect(message.direction).to eq("outbound")
      expect(alarms.length).to eq(1)
      expect(Familiar::Alarms.quick?(alarms.first)).to be(true)
      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      expect(WebPushNotifications).to have_received(:send_to_familiar)
      expect(chips.last.metadata).to include("talent_name" => "alarm", "source" => "fast_path")

      Familiar::Timers.on_fired(alarms.first.tap { |t| t.update!(fired_at: Time.current) })

      expect(chips.length).to eq(1)
      expect(convo.messages.where(direction: :inbound).map(&:body)).to eq([chips.first.body])
    end

    it "takes the punctuation people actually type, and leaves anything longer to the model" do
      ["alarm", "ALARM", "Alarm!", "alarm.", " alarm ", "alarm!!"].each do |text|
        expect(Familiar::Alarms.bare_request?(text)).to be(true), "expected #{text.inspect} to ring"
      end
      [
        "alarm in 20 minutes",
        "alarm at 7",
        "set an alarm for 6:30",
        "alarm when the washer finishes",
        "cancel the alarm",
        "what alarms do I have",
        "alarm?",
      ].each do |text|
        expect(Familiar::Alarms.bare_request?(text)).to be(false), "expected #{text.inspect} to go to the model"
      end
    end

    it "actually hands a longer one on rather than ringing" do
      say!("alarm in 20 minutes")

      expect(alarms).to be_empty
      expect(FamiliarDeliverWorker).to have_received(:perform_async)
    end

    # Setting one off from the Mac CLI, a cron, or an Arcana bash step: `hidden`
    # keeps the asking words out of the thread while what Familiar says stays.
    describe "triggering one without a visible message" do
      def say_hidden!(body)
        MessageIntake.call(user: user, conversation: convo, body: body, metadata: { hidden: true })
      end

      it "still rings, hides their message, and leaves the chip visible" do
        expect(say_hidden!("alarm").metadata["hidden"]).to be(true)
        expect(alarms.length).to eq(1)
        expect(chips.last.metadata["hidden"]).to be_nil
      end

      # `fake!` because the suite runs Sidekiq inline and a five-minute
      # countdown would have TimerFireWorker reschedule itself forever.
      it "works the same for a timer" do
        Sidekiq::Testing.fake! { say_hidden!("5m pasta") }

        expect(Timer.where(user_id: user.id).count).to eq(1)
        expect(convo.messages.where(direction: :outbound).last.metadata["hidden"]).to be(true)
      end
    end

    it "only fires on a Familiar thread" do
      shell = user.conversations.create!(mode: :bash, name: "Terminal")

      MessageIntake.call(user: user, conversation: shell, body: "alarm")

      expect(alarms).to be_empty
    end

    # The bubble is already posted, and losing what they typed is worse than a
    # missing alarm.
    it "still returns their message when ringing blows up" do
      allow(Familiar::Timers).to receive(:create!).and_raise("boom")
      allow(Familiar::Errors).to receive(:report)

      expect(say!("alarm")&.body).to eq("alarm")
      expect(Familiar::Errors).to have_received(:report)
    end
  end
end
