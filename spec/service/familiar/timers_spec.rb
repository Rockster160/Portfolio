require "rails_helper"

RSpec.describe Familiar::Timers do
  describe "timers" do
    let(:user) { create(:user) }

    # Familiar::Timers.create! starts the countdown, which schedules a fire job. The
    # suite runs Sidekiq inline by default, so without fake! the fire worker would
    # run immediately. fake! keeps the scheduled job queued instead.
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      TimerFireWorker.clear
    end

    # Serving a plain timer request from Rails skips a model round trip that costs
    # several seconds and might not call the talent at all. The whole risk is
    # hijacking a message that meant something else, so the negatives below matter
    # more than the positives.
    describe ".parse_request" do
      def parse(text) = described_class.parse_request(text)

      it "reads durations, labels and explicit timer phrasings", :aggregate_failures do
        [
          ["5m", 300, nil],
          ["90s", 90, nil],
          ["2h", 7200, nil],
          ["45 min", 2700, nil],
          ["5m pasta", 300, "pasta"],
          ["10 min tea", 600, "tea"],
          ["1h30m", 5400, nil],
          ["1h 30m", 5400, nil],
          ["timer for 5s", 5, nil],
          ["Set a timer for 1m", 60, nil],
          ["set a timer for 10 minutes", 600, nil],
          ["start a timer for 20m laundry", 1200, "laundry"],
          ["timer 10m", 600, nil],
          # "timer" is the word for the thing, never its name.
          ["10m timer", 600, nil],
          ["10 min timer", 600, nil],
          ["10m timer for pasta", 600, "pasta"],
          ["5m timer for the pasta", 300, "pasta"],
          ["20m for the laundry", 1200, "laundry"],
          # Saying "timer" outright is unambiguous however politely it's asked.
          ["timer for 5m please", 300, nil],
        ].each { |text, seconds, label|
          expect(parse(text)).to eq({ seconds: seconds, label: label }), text
        }
      end

      # Hijacking a message that meant something else is the whole risk: a
      # reported duration would swallow a chore completion.
      it "leaves anything that isn't a countdown request to the model", :aggregate_failures do
        [
          "20 minutes of stretching",
          "5 min walk done",
          "2 hours of sleep",
          "30m left on the roast",
          "15 min ago",
          "I did 20 minutes of stretching",
          "remind me in 5 minutes to call mom",
          "how long is 5m",
          "hey",
          "",
          "5m?",
          # Implausibly long, so likelier narration than a countdown.
          "8 hours sleep",
          "8h",
          "5m pasta and also start the dishwasher please",
          # A duration wrapped in a request to the companion.
          "2 hours early please Suki",
          "2 hours please",
          "10 min remind me",
          "5 min let me know",
          # A time to start it at, not a name for it.
          "2h at 12:30",
          "timer for 2h at 12:30",
          "2h from 12:30",
          "30m at 3pm",
        ].each { |text| expect(parse(text)).to be_nil, text.inspect }
      end
    end

    # The fast path answers nothing: it posts a chip and returns without a turn.
    # Firing it on a reply to Familiar's own question leaves the question hanging,
    # and the person has to say the whole thing again.
    describe ".parse_request in a conversation" do
      let(:conversation) { user.conversations.create!(mode: :familiar, name: "Familiar") }

      def familiar_says(body, kind: :familiar, **meta)
        conversation.messages.create!(
          user: user, direction: :inbound, state: :delivered,
          body: body, metadata: { "kind" => kind.to_s }.merge(meta.stringify_keys),
          delivered_at: Time.current
        )
      end

      def parse(text) = described_class.parse_request(text, conversation: conversation)

      it "declines a bare duration answering a question Familiar just asked" do
        familiar_says("Ja, I can do that! How early do you want the nudge, before 6 PM?")

        expect(parse("2 hours")).to be_nil
      end

      # Suki's persona terminates nearly everything in "!", so a question from her
      # routinely carries no question mark at all.
      it "reads a question that ends in an exclamation mark as a question" do
        familiar_says("Absolutely! What do you want on it!")

        expect(parse("20 min")).to be_nil
      end

      it "still fast-paths after an ordinary Familiar reply" do
        familiar_says("Popped that on your list!")

        expect(parse("5m pasta")).to eq(seconds: 300, label: "pasta")
      end

      # A receipt chip isn't Familiar asking anything, and one lands after most
      # tool calls - treating it as prose would disable the fast path constantly.
      it "ignores receipt chips when deciding" do
        familiar_says("Suki set a 5 min timer for pasta ⏲", kind: :familiar_activity)

        expect(parse("10m tea")).to eq(seconds: 600, label: "tea")
      end

      # A card is answered by tapping it, not by typing at it.
      it "ignores a form card, which is not a question anybody types into" do
        familiar_says("Who did: Puppy Down?", kind: :familiar_reply, source: "form")

        expect(parse("12m")).to eq(seconds: 720, label: nil)
      end

      # The half that must keep working: a real question is prose, with no source.
      it "still declines a bare duration after a real question" do
        familiar_says("Who did: Puppy Down?", kind: :familiar_reply, source: "form")
        familiar_says("How long do you want it for?")

        expect(parse("12m")).to be_nil
      end

      it "takes an explicit timer request even mid-question" do
        familiar_says("How long do you want it for?")

        expect(parse("timer for 10m")).to eq(seconds: 600, label: nil)
      end

      it "fast-paths in an empty thread" do
        expect(parse("5m")).to eq(seconds: 300, label: nil)
      end
    end

    describe ".quick_set!" do
      let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }

      it "starts the timer and posts the same chip the talent path posts" do
        chip = described_class.quick_set!(user, convo, seconds: 300, label: "pasta")

        expect(chip.metadata["kind"]).to eq("familiar_activity")
        expect(chip.metadata["talent_name"]).to eq("set_timer")
        expect(user.timers.where(kind: :countdown).count).to eq(1)
        expect(described_class.live_for(user).first.duration_ms).to eq(300_000)
      end

      it "returns nil rather than raising when the timer can't start" do
        allow(TimerFireWorker).to receive(:perform_at).and_raise(StandardError, "redis down")
        allow(Familiar::Errors).to receive(:report)

        expect(described_class.quick_set!(user, convo, seconds: 60)).to be_nil
      end

      # Nobody composes a fast-pathed timer, so its chip is the only trace in
      # history that the request was answered.
      it "leaves a trace the model can see, so the next turn knows it happened" do
        convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "set a timer for 50 minutes to rotate laundry",
        )
        described_class.quick_set!(user, convo, seconds: 3000, label: "rotate laundry")
        last = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Okay! What next?")

        turns = Familiar::Oracle::History.build(convo.reload, upto: last)

        expect(turns.pluck(:role)).to eq(%i[user assistant user])
        expect(turns[1][:content]).to include("50 min timer")
      end

      it "still keeps ordinary receipt chips out, since a reply already covers those" do
        convo.messages.create!(
          user:      user,
          direction: :inbound,
          state:     :delivered,
          body:      "Byte will send you a reminder at 5pm",
          metadata:  { "kind" => "familiar_activity", "talent_name" => "schedule_reminder", "ok" => true },
        )
        last = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "thanks")

        history = Familiar::Oracle::History.build(convo.reload, upto: last)
        expect(history.pluck(:role)).to eq([:user])
      end
    end

    describe ".page_for" do
      it "creates a single hidden Familiar page and reuses it" do
        page = described_class.page_for(user)
        expect(page.slug).to eq("__familiar")
        expect(described_class.page_for(user)).to eq(page)
        expect(user.timer_pages.where(slug: Familiar::Timers::PAGE_SLUG).count).to eq(1)
      end

      it "leaves a page of the person's own called familiar alone" do
        theirs = user.timer_pages.create!(name: "Familiar", slug: "familiar")
        expect(described_class.page_for(user)).not_to eq(theirs)
      end
    end

    describe ".archive_finished!" do
      it "archives acknowledged timers a day old, keeping running and recent ones" do
        page    = described_class.page_for(user)
        old     = create(:timer, user: user, timer_page: page, updated_at: 2.days.ago)
        recent  = create(:timer, user: user, timer_page: page)
        running = create(:timer, user: user, timer_page: page, started_at: 3.days.ago, updated_at: 2.days.ago)

        described_class.archive_finished!(page)

        expect(old.reload.archived_at).to be_present
        expect(recent.reload.archived_at).to be_nil
        expect(running.reload.archived_at).to be_nil
      end
    end

    describe ".create!" do
      it "starts a countdown on the Familiar page and broadcasts :created" do
        Sidekiq::Testing.fake! {
          TimerFireWorker.clear
          timer = described_class.create!(user: user, seconds: 300, label: "Pasta")

          expect(timer.countdown?).to be(true)
          expect(timer.duration_ms).to eq(300_000)
          expect(timer.name).to eq("Pasta")
          expect(timer.timer_page).to eq(described_class.page_for(user))
          expect(timer.running?).to be(true)
          expect(TimerFireWorker.jobs.size).to eq(1)
          expect(MonitorChannel).to have_received(:broadcast_to).with(
            user, hash_including(data: hash_including(reason: :created))
          )
        }
      end

      it "clamps absurd durations and tolerates a blank label" do
        timer = described_class.create!(user: user, seconds: 10_000_000, label: nil)
        expect(timer.duration_ms).to eq(described_class::MAX_SECONDS * 1000)
        expect(timer.name).to eq("")
      end

      it "anchors an :message countdown to the person's last sent message, not now" do
        convo = user.conversations.create!(mode: :familiar)
        sent_at = 40.seconds.ago
        convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "timer 3m", created_at: sent_at)

        timer = described_class.create!(user: user, seconds: 180, conversation: convo, anchor: :message)

        # end_at = sent_at + 180s, so remaining is ~140s, not the full 180.
        expect(timer.end_at).to be_within(2.seconds).of(sent_at + 180.seconds)
        expect(timer.remaining_ms).to be < 180_000
      end

      it "counts a Button's countdown from the press, not the last typed message" do
        convo = user.conversations.create!(mode: :familiar)
        convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "set button", created_at: 30.seconds.ago,
        )
        pressed_at = 2.seconds.ago
        convo.messages.create!(
          user:       user,
          direction:  :inbound,
          state:      :delivered,
          body:       "…",
          metadata:   { kind: :familiar_reply, source: :quick_action, hidden: true },
          created_at: pressed_at,
        )

        timer = described_class.create!(user: user, seconds: 60, conversation: convo, anchor: :message)

        expect(timer.end_at).to be_within(1.second).of(pressed_at + 60.seconds)
      end

      # The back-date is NOT clamped to protect short countdowns. A "5 minute
      # timer" ends five minutes after it was asked for, and trimming that to keep
      # a short one alive would make every timer end at a slightly different offset
      # than requested. A short timer landing already spent is honest; the answer
      # is to not spend seconds in a model round trip (see the fast path).
      it "honours the request time even when that leaves the countdown spent" do
        convo = user.conversations.create!(mode: :familiar)
        convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "timer for 5s", created_at: 8.seconds.ago,
        )

        timer = described_class.create!(user: user, seconds: 5, conversation: convo, anchor: :message)

        expect(timer.end_at).to be < Time.current
      end

      # Resuming a zero-remaining pause would reschedule a fire in the past and
      # re-arm at zero forever.
      it "will not pause a countdown that has nothing left" do
        timer = described_class.create!(user: user, seconds: 60)
        timer.update_columns(started_at: 2.minutes.ago, end_at: 1.minute.ago)

        timer.pause!

        expect(timer.reload).not_to be_paused
        expect(timer.paused_remaining_ms).to be_nil
      end

      it "leaves no timer and raises when the fire can't be scheduled" do
        allow(TimerFireWorker).to receive(:perform_at).and_raise(StandardError, "redis down")

        expect {
          described_class.create!(user: user, seconds: 120)
        }.to raise_error(StandardError)
        expect(user.timers.where(kind: :countdown).count).to eq(0)
      end

      it "falls back to now when the last send is stale or absent" do
        convo = user.conversations.create!(mode: :familiar)
        convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "old", created_at: 3.hours.ago)

        timer = described_class.create!(user: user, seconds: 120, conversation: convo)
        expect(timer.remaining_ms).to be_within(2000).of(120_000)
      end
    end

    describe ".live_for / .familiar_timer?" do
      it "returns only live Familiar-page timers and identifies them" do
        familiar_timer = described_class.create!(user: user, seconds: 120)
        other_page = user.timer_pages.create!(slug: "work", name: "Work")
        hearth_timer = user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: other_page)

        ids = described_class.live_for(user).map(&:id)
        expect(ids).to include(familiar_timer.id)
        expect(ids).not_to include(hearth_timer.id)

        expect(described_class.familiar_timer?(user, familiar_timer)).to be(true)
        expect(described_class.familiar_timer?(user, hearth_timer)).to be(false)
      end

      it "excludes finished / never-started timers so they don't resurrect on reload" do
        page = described_class.page_for(user)
        running = described_class.create!(user: user, seconds: 120)
        confirmed = described_class.create!(user: user, seconds: 120)
        confirmed.confirm! # acknowledged → not archived, but should NOT come back
        never_started = user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: page)

        ids = described_class.live_for(user).map(&:id)
        expect(ids).to eq([running.id])
        expect(ids).not_to include(confirmed.id, never_started.id)
      end
    end

    describe ".on_fired" do
      before { allow(WebPushNotifications).to receive(:send_to_familiar) }

      it "posts a Familiar message into the conversation when a familiar timer fires" do
        convo = Familiar::CompanionRelay.conversation_for(user)
        timer = described_class.create!(user: user, seconds: 60, label: "Pasta")

        expect { described_class.on_fired(timer) }.to(
          change { convo.messages.where(direction: :inbound).count }.by(1),
        )

        msg = convo.messages.where(direction: :inbound).order(:created_at).last
        expect(msg.body).to include("Pasta").and(include("Time's up"))
        expect(msg.metadata["source"]).to eq("timer")
        expect(WebPushNotifications).to have_received(:send_to_familiar)
      end

      it "does nothing for a timer that isn't Familiar's" do
        other_page = user.timer_pages.create!(slug: "work", name: "Work")
        hearth = user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: other_page)

        expect { described_class.on_fired(hearth) }.not_to(change(Message, :count))
      end
    end

    describe ".humanize_seconds" do
      it "phrases durations" do
        expect(described_class.humanize_seconds(45)).to eq("45 sec")
        expect(described_class.humanize_seconds(300)).to eq("5 min")
        expect(described_class.humanize_seconds(90)).to eq("1 min 30 sec")
        expect(described_class.humanize_seconds(7200)).to eq("2 hr")
        expect(described_class.humanize_seconds(7364)).to eq("2 hr 2 min 44 sec")
      end
    end

    describe "a timer that starts later" do
      let(:zone)   { Time.find_zone(user.timezone) }
      let(:talent) { Familiar::Talents[:set_timer] }
      let(:convo)  { user.conversations.create!(mode: :familiar) }
      let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }

      before { allow(WebPushNotifications).to receive(:send_to_familiar) }

      def set(payload)
        payload = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
        Familiar::Talents.dispatch(talent, JSON.parse(payload.to_json).symbolize_keys, ctx)
      end

      it "shows a silent chip until 12:30, then starts the full two hours" do
        travel_to(zone.local(2026, 11, 5, 11, 56, 0)) {
          result = set({ starts_at: "2026-11-05T12:30:00", minutes: 120 })
          held   = Timer.find(result[:data][:timer_id])

          expect(held.end_at).to eq(zone.local(2026, 11, 5, 12, 30, 0))
          expect(held.name).to eq("2 hr timer starts")
          expect(described_class.wait?(held)).to be(true)
          expect(result[:data][:starts_at]).to eq("12:30pm")
          expect(described_class.live_for(user)).to contain_exactly(held)
        }

        travel_to(zone.local(2026, 11, 5, 12, 30, 3)) {
          held = described_class.live_for(user).first
          expect { described_class.on_fired(held) }.not_to(change(Message, :count))

          running = described_class.live_for(user).to_a
          expect(running.size).to eq(1)
          expect(running.first.duration_ms).to eq(7_200_000)
          expect(running.first.end_at).to eq(zone.local(2026, 11, 5, 14, 30, 0))
          expect(described_class.wait?(running.first)).to be(false)
          expect(held.reload.archived_at).to be_present
        }
      end

      it "keeps the label and runs from the start time to an end time" do
        travel_to(zone.local(2026, 11, 5, 11, 56, 0)) {
          result = set({ starts_at: "2026-11-05T12:30:00", ends_at: "2026-11-05T14:15:00", label: "Take-home" })

          expect(result[:data][:seconds]).to eq(105 * 60)
          expect(Timer.find(result[:data][:timer_id]).name).to eq("Take-home starts")
          expect(talent[:receipt].call(result[:data], ctx)).to eq(
            "#{ctx.familiar_name} will start a 1 hr 45 min timer for Take-home at 12:30pm ⏲",
          )
        }

        travel_to(zone.local(2026, 11, 5, 12, 30, 2)) {
          described_class.on_fired(described_class.live_for(user).first)
          timer = described_class.live_for(user).first
          expect(timer.name).to eq("Take-home")
          expect(timer.end_at).to eq(zone.local(2026, 11, 5, 14, 15, 0))
        }
      end

      it "tells Familiar it hasn't started yet" do
        travel_to(zone.local(2026, 11, 5, 11, 56, 0)) {
          set({ starts_at: "2026-11-05T12:30:00", minutes: 120 })
          remaining = Familiar::Context.send(:running_timers, user).first[:remaining]
          expect(remaining).to eq("not started - a 2 hr timer starting at 12:30pm")
        }
      end

      it "refuses a start that has gone, is a day off, ends first, or repeats", :aggregate_failures do
        travel_to(zone.local(2026, 11, 5, 13, 0, 0)) {
          confirm = ->(payload) { talent[:confirm].call(payload, ctx) }
          expect { confirm.call({ starts_at: "2026-11-05T12:30:00", minutes: 120 }) }.to raise_error(/already passed/)
          expect { confirm.call({ starts_at: "2026-11-06T14:00:00", minutes: 120 }) }.to raise_error(/24 hours/)
          expect {
            confirm.call({ starts_at: "2026-11-05T15:00:00", ends_at: "2026-11-05T14:00:00" })
          }.to raise_error(/before it starts/)
          expect {
            confirm.call({ starts_at: "2026-11-05T15:00:00", minutes: 30, repeat: true })
          }.to raise_error(/can't repeat/)
        }
      end
    end

    describe "set_timer talent" do
      it "creates a timer on execute" do
        talent = Familiar::Talents[:set_timer]

        convo = user.conversations.create!(mode: :familiar)
        ctx = Familiar::TalentContext.new(user, conversation: convo)
        result = Familiar::Talents.dispatch(talent, { seconds: 60, label: "Tea" }, ctx)

        expect(result[:ok]).to be(true)
        expect(Timer.find(result[:data][:timer_id]).name).to eq("Tea")
      end

      # The talent does the clock subtraction, not the model.
      it "runs until a clock time, counted from now" do
        talent = Familiar::Talents[:set_timer]
        zone = Time.find_zone(user.timezone)
        travel_to(zone.local(2026, 10, 23, 15, 14, 0)) {
          ctx = Familiar::TalentContext.new(user, conversation: user.conversations.create!(mode: :familiar))
          payload = { ends_at: "2026-10-23T17:25:00" }
          payload = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
          result = Familiar::Talents.dispatch(talent, JSON.parse(payload.to_json).symbolize_keys, ctx)

          expect(result[:data][:seconds]).to eq(131 * 60)
          expect(Timer.find(result[:data][:timer_id]).end_at).to eq(zone.local(2026, 10, 23, 17, 25, 0))
        }
      end

      it "refuses a clock time that has already gone" do
        ctx = Familiar::TalentContext.new(user)
        expect {
          Familiar::Talents[:set_timer][:confirm].call({ ends_at: 5.minutes.ago.iso8601 }, ctx)
        }.to raise_error(/already passed/)
      end
    end

    # A hearth shows only the timers attached to it; the chat shows them all.
    describe "hearths" do
      let(:chat)   { user.conversations.create!(mode: :familiar) }
      let(:hearth) { user.conversations.create!(mode: :familiar, name: "Kitchen", metadata: { "hearth" => true }) }
      let(:other)  { user.conversations.create!(mode: :familiar, name: "Office", metadata: { "hearth" => true }) }

      it "attaches a timer started from a hearth to that hearth, and one from the chat to none" do
        on_hearth = described_class.create!(user: user, seconds: 60, conversation: hearth)
        in_chat = described_class.create!(user: user, seconds: 60, conversation: chat)

        expect(described_class.hearth_id(on_hearth)).to eq(hearth.id)
        expect(described_class.hearth_id(in_chat)).to be_nil
        expect(described_class.live_for_hearth(hearth)).to eq([on_hearth])
        expect(described_class.live_for_hearth(other)).to be_empty
        expect(described_class.live_for(user)).to contain_exactly(on_hearth, in_chat)
      end

      it "lets set_timer name a hearth from the chat" do
        hearth
        talent  = Familiar::Talents[:set_timer]
        ctx     = Familiar::TalentContext.new(user, conversation: chat)
        payload = { minutes: 5, hearth: "kitchen hearth" }
        resolved = talent[:confirm].call(payload, ctx)[:resolved]
        result = Familiar::Talents.dispatch(talent, payload.merge(resolved), ctx)

        expect(described_class.hearth_id(Timer.find(result[:data][:timer_id]))).to eq(hearth.id)
      end

      it "shows a timer on every hearth watching one of its groups" do
        hearth.update!(chore_tags: ["Home"])
        grouped = described_class.create!(user: user, seconds: 60, place: described_class.placement(chat, groups: "home"))

        expect(described_class.groups(grouped)).to eq(["home"])
        expect(described_class.live_for_hearth(hearth)).to eq([grouped])
        expect(described_class.live_for_hearth(other)).to be_empty
      end

      it "shows every timer on an All hearth, until its timers are switched off" do
        hearth.update!(chore_tags: ["All"])
        in_chat = described_class.create!(user: user, seconds: 60, conversation: chat)

        expect(described_class.live_for_hearth(hearth)).to eq([in_chat])
        expect(described_class.live_for_hearth(other)).to be_empty

        hearth.update!(metadata: hearth.metadata.merge("timer_alerts" => false))
        expect(described_class.live_for_hearth(hearth)).to be_empty
      end

      it "leaves a regular timer off an All hearth" do
        hearth.update!(chore_tags: ["All"])
        user.timers.create!(kind: :countdown, duration_ms: 60_000, started_at: Time.current)

        expect(described_class.live_for_hearth(hearth)).to be_empty
      end

      describe "in a household" do
        let(:house) { create(:chore_household) }
        let!(:housemate) { create(:user, chore_household_id: house.id) }
        let(:theirs) {
          housemate.conversations.create!(
            mode: :familiar, name: "Living Room", metadata: { "hearth" => true, "chore_tags" => ["Home"] },
          )
        }

        before { user.update!(chore_household_id: house.id) }

        it "puts a timer on a housemate's hearth once it's shared" do
          mine = described_class.create!(user: user, seconds: 60, place: described_class.placement(chat, groups: "Home"))
          expect(described_class.live_for_hearth(theirs)).to be_empty

          theirs.update!(metadata: theirs.metadata.merge("shared" => true))
          expect(described_class.live_for_hearth(theirs)).to eq([mine])
        end

        it "lets set_timer name a housemate's shared hearth" do
          theirs.update!(metadata: theirs.metadata.merge("shared" => true))
          ctx = Familiar::TalentContext.new(user, conversation: chat)

          resolved = Familiar::Talents[:set_timer][:confirm].call({ minutes: 5, hearth: "Living Room" }, ctx)[:resolved]
          expect(resolved[:hearth_id]).to eq(theirs.id)
        end

        it "tells the household about a placed timer, and only its owner about one in the chat" do
          placed = described_class.create!(user: user, seconds: 60, place: described_class.placement(chat, groups: "Home"))
          alone  = described_class.create!(user: user, seconds: 60, conversation: chat)

          expect(described_class.audience(placed)).to include(user, housemate)
          expect(described_class.audience(alone)).to eq([user])
        end

        it "puts every household timer on a shared All hearth, and tells the household" do
          alone = described_class.create!(user: user, seconds: 60, conversation: chat)
          theirs.update!(metadata: theirs.metadata.merge("chore_tags" => ["All"]))
          expect(described_class.live_for_hearth(theirs)).to be_empty
          expect(described_class.audience(alone)).to eq([user])

          theirs.update!(metadata: theirs.metadata.merge("shared" => true))
          expect(described_class.live_for_hearth(theirs)).to eq([alone])
          expect(described_class.audience(alone)).to include(user, housemate)
          expect(described_class.reachable(housemate, alone.id)).to eq(alone)

          theirs.update!(metadata: theirs.metadata.merge("timer_alerts" => false))
          expect(described_class.audience(alone)).to eq([user])
          expect(described_class.reachable(housemate, alone.id)).to be_nil
        end

        it "lets a housemate reach a placed timer from the hearth, but not one in the chat" do
          placed = described_class.create!(user: user, seconds: 60, place: described_class.placement(chat, groups: "Home"))
          alone  = described_class.create!(user: user, seconds: 60, conversation: chat)

          expect(described_class.reachable(housemate, placed.id)).to eq(placed)
          expect(described_class.reachable(housemate, alone.id)).to be_nil
          expect(described_class.reachable(user, alone.id)).to eq(alone)
        end
      end

      it "says which hearths there are when the name matches none" do
        hearth
        ctx = Familiar::TalentContext.new(user, conversation: chat)

        expect { Familiar::Talents[:set_timer][:confirm].call({ minutes: 5, hearth: "Garage" }, ctx) }
          .to raise_error(/no hearth called "Garage".*Kitchen \(Byte\)/)
      end

      it "finds a hearth by its pet's name when no hearth has that name" do
        hearth.update!(familiar_theme: :moss)
        ctx = Familiar::TalentContext.new(user, conversation: chat)

        resolved = Familiar::Talents[:set_timer][:confirm].call({ minutes: 5, hearth: "Moss's" }, ctx)
        expect(resolved[:resolved][:hearth_id]).to eq(hearth.id)
        expect(Familiar::Timers.find_hearth!(user, "moss")).to eq(hearth)
      end

      it "takes a hearth's own name over a pet of the same name" do
        hearth.update!(familiar_theme: :moss)
        named = user.conversations.create!(
          mode: :familiar, name: "Moss", metadata: { "hearth" => true },
        )

        expect(Familiar::Timers.find_hearth!(user, "Moss")).to eq(named)
      end

      it "asks which hearth when the pet named is on more than one" do
        hearth.update!(familiar_theme: :moss)
        user.conversations.create!(
          mode: :familiar, name: "Office", familiar_theme: :moss, theme_chosen: true,
          metadata: { "hearth" => true },
        )

        expect { Familiar::Timers.find_hearth!(user, "Moss") }
          .to raise_error(/more than one hearth has Moss.*Kitchen, Office/)
      end
    end

    describe "cancel_timer talent" do
      let(:convo)  { user.conversations.create!(mode: :familiar) }
      let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }
      let(:talent) { Familiar::Talents[:cancel_timer] }

      # The real path: Familiar::Oracle::Turn resolves the call through `confirm`, then
      # ProposalBuilder executes with the resolved ids folded into the payload.
      def cancel(match)
        payload  = { match: match }
        resolved = talent[:confirm].call(payload, ctx)[:resolved]
        Familiar::Talents.dispatch(talent, payload.merge(resolved), ctx)
      end

      it "stops a timer by label and takes it off the hero" do
        described_class.create!(user: user, seconds: 300, label: "pasta")

        result = cancel("pasta")

        expect(result[:ok]).to be(true)
        expect(described_class.live_for(user)).to be_empty
      end

      it "stops every one of them on 'all'" do
        described_class.create!(user: user, seconds: 300, label: "pasta")
        described_class.create!(user: user, seconds: 600, label: "tea")

        result = cancel("all")

        expect(result[:data][:stopped]).to eq(2)
        expect(described_class.live_for(user)).to be_empty
      end

      # The commonest timer is "5m" with no label at all, so matching on name
      # would miss exactly the one they're looking at.
      it "stops the only running timer even when they name it something else" do
        described_class.create!(user: user, seconds: 300)

        expect(cancel("the countdown")[:data][:stopped]).to eq(1)
      end

      it "leaves timers on their ordinary hearth alone" do
        page = user.timer_pages.create!(slug: "work", name: "Work")
        hearth = user.timers.create!(kind: :countdown, duration_ms: 60_000, timer_page: page)
        hearth.start!

        expect { cancel("all") }.to raise_error(/nothing is running/i)
        expect(hearth.reload.archived_at).to be_nil
      end

      it "says nothing is running rather than claiming it can't reach them" do
        expect { cancel("pasta") }.to raise_error(/nothing is running/i)
      end

      it "reports a name that matches none of them" do
        described_class.create!(user: user, seconds: 300, label: "pasta")
        described_class.create!(user: user, seconds: 600, label: "tea")

        expect { cancel("laundry") }.to raise_error(/no timer matching/i)
      end
    end

    describe "running_timers context" do
      let(:convo) { user.conversations.create!(mode: :familiar) }

      it "shows what's on the clock so Familiar can answer and cancel" do
        described_class.create!(user: user, seconds: 300, label: "pasta")

        row = Familiar::Context.build(user, convo)[:running_timers].first

        expect(row[:label]).to eq("pasta")
        expect(row[:remaining]).to include("left")
      end

      it "is empty rather than absent when nothing is counting" do
        expect(Familiar::Context.build(user, convo)[:running_timers]).to eq([])
      end
    end
  end

  # A lookout that starts a COUNTDOWN instead of saying something.
  describe "a timer set by a lookout" do
    let(:user) { create(:user) }
    let!(:list_spell) {
      Spell.create!(
        user: user, name: "Claude List Log", attunement: "item:action:added",
        code: "", enabled: true, familiar_enabled: true
      )
    }
    let!(:list)  { user.lists.create!(name: "Claude").tap { |l| user.user_lists.create!(list: l) } }
    let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      Rails.cache.delete("arcana:wired_scopes:#{user.id}")
    end

    def run(payload)
      markers = [{ talent_name: :remind_when, payload: payload, span: [0, 0] }]
      Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
    end

    def claude_list(**extra)
      {
        text:        "Claude list got something",
        when:        "custom",
        attunement:  "item:action:added item:list:name:/^Claude$/",
        when_phrase: "when something is added to the Claude list",
        repeat:      true,
        **extra,
      }
    end

    describe "setting one" do
      it "makes a timer lookout carrying the countdown length" do
        expect { run(claude_list(timer: 1)) }.to change(Lookout, :count).by(1)

        lookout = Lookout.last
        expect(lookout.kind).to eq("timer")
        expect(lookout).to be_timer
        expect(lookout.timer_seconds).to eq(1)
      end

      it "still makes an ordinary reminder lookout when no timer is named" do
        run(claude_list)

        expect(Lookout.last.kind).to eq("prompt")
        expect(Lookout.last.timer_seconds).to be_zero
      end

      it "does not both tell someone else and set a timer" do
        create(:user, username: "chelsea")

        run(claude_list(timer: 1, notify: "chelsea"))

        expect(Lookout.count).to eq(0)
      end

      it "caps an absurd countdown at what the timer stack would take anyway" do
        run(claude_list(timer: 9_999_999))

        expect(Lookout.last.timer_seconds).to eq(Familiar::Timers::MAX_SECONDS)
      end
    end

    describe "when it fires" do
      let!(:lookout) {
        run(claude_list(timer: 1))
        Lookout.last
      }

      it "starts a countdown named for what the lookout was about" do
        expect {
          Familiar::LookoutMatcher.fire!(lookout)
        }.to change { user.timers.count }.by(1)

        expect(user.timers.order(:id).last).to have_attributes(duration_ms: 1_000, name: "Claude list got something")
      end

      it "keeps firing while the lookout repeats" do
        Familiar::LookoutMatcher.fire!(lookout)
        lookout.reload.update!(metadata: lookout.metadata.except("last_signature"))

        expect { Familiar::LookoutMatcher.fire!(lookout) }.to change { user.timers.count }.by(1)
      end

      it "leaves the thread alone — the alarm is the message" do
        said = -> { convo.messages.where("metadata->>'source' = 'lookout'").count }

        expect { Familiar::LookoutMatcher.fire!(lookout) }.not_to change(said, :call)
      end
    end

    # A timer lookout and a reminder lookout read identically in context otherwise.
    it "says what it does when Familiar looks at its lookouts" do
      run(claude_list(timer: 1))

      listed = Familiar::Context.send(:active_lookouts, convo)

      expect(listed.first[:does]).to eq("starts a 1 sec timer")
    end
  end
end
