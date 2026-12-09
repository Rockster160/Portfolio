require "rails_helper"

# A person's Today briefing as one prompt: the built-in parts by marker, their
# own lines, Jil tasks run into those, and braces saying how often.
RSpec.describe Buddy::BriefingPrefs do
  let(:user) { create(:user) }
  let(:chat) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }
  let(:never) { instance_double(Random, rand: 99) }
  let(:always) { instance_double(Random, rand: 0) }

  def returning(code)
    create(:task, user: user, code: code)
  end

  def plan(rng: always, now: Time.current)
    described_class.plan(user, now: now, rng: rng)
  end

  describe ".save!" do
    it "is the default until something else is saved, and again once emptied", :aggregate_failures do
      expect(described_class.prompt(user)).to eq(described_class::DEFAULT_PROMPT)

      described_class.save!(user, prompt: "[weather]\nCount down to Friday.")
      expect(described_class.prompt(user)).to eq("[weather]\nCount down to Friday.")

      described_class.save!(user, prompt: " ")
      expect(described_class.prompt(user)).to eq(described_class::DEFAULT_PROMPT)
    end

    it "leaves the rest of the person's Byte settings alone" do
      user.update!(byte_prefs: { "affirmation" => false })
      described_class.save!(user, prompt: "Hello")

      expect(user.reload.byte_affirmation?).to be(false)
    end

    it "refuses braces it doesn't understand, naming the line", :aggregate_failures do
      expect { described_class.save!(user, prompt: "[weather] {sometimes}") }.to raise_error(ArgumentError, /\[weather\] \{sometimes\}/)
      expect { described_class.save!(user, prompt: "Hi {cron: nope}") }.to raise_error(ArgumentError)
      expect {
        described_class.save!(user, prompt: "x" * (described_class::PROMPT_MAX + 1))
      }.to raise_error(ArgumentError)
    end
  end

  describe ".rules" do
    it "reads chance, caps and days", :aggregate_failures do
      expect(described_class.rules("25%")).to eq(chance: 25)
      expect(described_class.rules("max 1 per 3 days")).to eq(max: [1, 3])
      expect(described_class.rules("max 2 per week")).to eq(max: [2, 7])
      expect(described_class.rules("weekdays, 25%")).to eq(cron: "0 0 * * 1-5", chance: 25)
      expect(described_class.rules("mon wed fri")).to eq(cron: "0 0 * * 1,3,5")
      expect(described_class.rules("cron: 30 8 * * 1,3")).to eq(cron: "0 0 * * 1,3")
    end
  end

  describe ".plan" do
    it "keeps the order they wrote, parts and their own lines together" do
      described_class.save!(user, prompt: "Good luck today.\n[weather]\n[chores]")

      expect(plan[:order].map { |line| line[:part] || line[:text] }).to eq(["Good luck today.", :weather, :jobs])
    end

    it "takes a chance line only when the roll lands", :aggregate_failures do
      described_class.save!(user, prompt: "Remind me to get some exercise in. {25%}")

      expect(plan(rng: always)[:order].pluck(:text)).to eq(["Remind me to get some exercise in."])
      expect(plan(rng: never)[:order]).to be_empty
    end

    it "keeps a line to its days" do
      described_class.save!(user, prompt: "[chores] {weekends}")
      saturday = Time.zone.parse("2026-12-12 20:00")
      monday = Time.zone.parse("2026-12-14 20:00")

      expect([plan(now: saturday), plan(now: monday)].map { |p| p[:order].size }).to eq([1, 0])
    end

    it "caps a line by the briefings it went out in" do
      described_class.save!(user, prompt: "Stretch. {max 1 per 3 days}")
      day = Time.zone.parse("2026-12-08 20:00")
      key = plan(now: day)[:order].first[:key]
      described_class.stamp!(user, [key], now: day)

      counts = [day + 1.day, day + 2.days, day + 3.days].map { |at| plan(now: at)[:order].size }
      expect(counts).to eq([0, 0, 1])
    end

    it "sets the stash's own spacing off its line rather than counting it", :aggregate_failures do
      described_class.save!(user, prompt: "[stashed] {max 2 per week}")

      expect(described_class.stash_spacing(user)).to eq(3.5.days)
      expect(Buddy::BriefingFacts.stash_spacing(user)).to eq(3.5.days)
      described_class.stamp!(user, [plan[:order].first[:key]])
      expect(plan[:order].size).to eq(1)
    end
  end

  describe "tasks in a line" do
    it "puts what a task returns where its marker was" do
      task = returning("x = Global.return(\"some exercise\")::String")
      described_class.save!(user, prompt: "Nudge them toward [jil:#{task.id}] today.")

      expect(plan[:order].pluck(:text)).to eq(["Nudge them toward some exercise today."])
    end

    it "leaves the line out when that's all it was and the task returns nothing" do
      task = returning("x = Global.return(\"\")::String")
      described_class.save!(user, prompt: "[jil:#{task.id}]\n[weather]")

      expect(plan[:order].pluck(:part)).to eq([:weather])
    end

    it "splits a Hash into the line and what is shown under the message" do
      task = returning(<<~JIL)
        h = Hash.new({
          p = Keyval.new("prompt", "Payday is in 3 days.")::Keyval
          s = Keyval.new("show", "| a | b |")::Keyval
        })::Hash
        x = Global.return(h)::Hash
      JIL
      described_class.save!(user, prompt: "[jil:#{task.id}]")

      expect(plan).to include(order: [hash_including(text: "Payday is in 3 days.")], show: ["| a | b |"])
    end

    it "runs only the person's own tasks" do
      other = create(:task, code: "x = Global.return(\"secret\")::String")
      described_class.save!(user, prompt: "Before [jil:#{other.id}] after")

      expect(plan[:order].pluck(:text)).to eq(["Before after"])
    end

    it "doesn't run a task on a day its line isn't due" do
      task = returning("x = Global.return(\"hi\")::String")
      described_class.save!(user, prompt: "[jil:#{task.id}] {25%}")
      plan(rng: never)

      expect(task.reload.executions).to be_empty
    end
  end

  describe "in the briefing" do
    before {
      allow(WeatherService).to receive_messages(week_outlook: "Rain Mon", today_figures: { high: 70, low: 50 }, week_days: [])
    }

    it "leaves a part with no line out of the facts" do
      described_class.save!(user, prompt: "[chores]")

      expect(Buddy::BriefingFacts.build(user, chat)[:weather]).to eq({})
    end

    it "carries their lines where they wrote them, with the rule asking for it", :aggregate_failures do
      user.update!(byte_prefs: { "briefing" => { "prompt" => "Get some exercise in today.\n[weather]" } })
      seed = Buddy::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Buddy::TodayBriefing::CUSTOM_HEADING}\nGet some exercise in today.\n\nWEATHER")
      expect(seed).to include(Buddy::TodayBriefing::WRITING_RULES[:custom])
      expect(seed).not_to include(Buddy::TodayBriefing::CLEAR_DAY)
    end

    it "says the day is clear before their lines when they are all there is", :aggregate_failures do
      described_class.save!(user, prompt: "Get some exercise in today.")
      seed = Buddy::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Buddy::TodayBriefing::CLEAR_DAY}\n\n#{Buddy::TodayBriefing::CUSTOM_HEADING}")
      expect(seed).not_to include(Buddy::TodayBriefing::EMPTY_DAY)
    end

    it "is absent, rule and all, on the default prompt" do
      seed = Buddy::TodayBriefing.seed(user, chat)

      expect(seed).not_to include(Buddy::TodayBriefing::CUSTOM_HEADING, Buddy::TodayBriefing::WRITING_RULES[:custom])
    end

    it "counts a line once the briefing goes out", :aggregate_failures do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(BuddyDeliverWorker).to receive(:deliver_after_commit)
      described_class.save!(user, prompt: "Stretch. {max 1 per week}")
      Buddy::TodayBriefing.post!(user, chat, source: :quick_action)

      expect(described_class.prefs(user.reload)["shown"].values).to eq([[Buddy::Day.today(user).iso8601]])
      expect(plan[:order]).to be_empty
    end

    it "puts what a task asked to show under the reply, after the forecast" do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_byte)
      seed = chat.byte_messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Write the Today.",
        metadata: {
          "kind"         => "buddy_trigger",
          "hidden"       => true,
          "buddy_action" => "today",
          "briefing"     => { "custom" => "Payday soon.", "show" => ["| Payday | 3 days |"] },
        }
      )
      Sidekiq::Testing.fake! {
        Buddy::GPT::Turn.run!(seed, client: FakeBuddyClient.new([{ text: "Good morning! Payday is close." }]))
      }

      reply = chat.byte_messages.where(direction: :inbound).order(:id).last.body
      expect(reply).to end_with("Payday is close.\n\n| Payday | 3 days |")
    end
  end
end
