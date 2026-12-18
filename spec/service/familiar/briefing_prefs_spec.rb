require "rails_helper"

# A person's Today briefing as one prompt: the built-in parts by marker, their
# own lines, spells run into those, and braces saying how often.
RSpec.describe Familiar::BriefingPrefs do
  let(:user) { create(:user) }
  let(:chat) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:never) { instance_double(Random, rand: 99) }
  let(:always) { instance_double(Random, rand: 0) }

  def returning(code)
    create(:spell, user: user, code: code)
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

    it "leaves the rest of the person's familiar settings alone" do
      user.update!(familiar_prefs: { "affirmation" => false })
      described_class.save!(user, prompt: "Hello")

      expect(user.reload.familiar_affirmation?).to be(false)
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
      expect(Familiar::BriefingFacts.stash_spacing(user)).to eq(3.5.days)
      described_class.stamp!(user, [plan[:order].first[:key]])
      expect(plan[:order].size).to eq(1)
    end
  end

  describe "spells in a line" do
    it "puts what a spell returns where its marker was" do
      spell = returning("x = Universal.return(\"some exercise\")::String")
      described_class.save!(user, prompt: "Nudge them toward [arcana:#{spell.id}] today.")

      expect(plan[:order].pluck(:text)).to eq(["Nudge them toward some exercise today."])
    end

    it "leaves the line out when that's all it was and the spell returns nothing" do
      spell = returning("x = Universal.return(\"\")::String")
      described_class.save!(user, prompt: "[arcana:#{spell.id}]\n[weather]")

      expect(plan[:order].pluck(:part)).to eq([:weather])
    end

    it "splits a Hash into the line and what is shown under the message" do
      spell = returning(<<~ARCANA)
        h = Hash.new({
          p = Keyval.new("prompt", "Payday is in 3 days.")::Keyval
          s = Keyval.new("show", "| a | b |")::Keyval
        })::Hash
        x = Universal.return(h)::Hash
      ARCANA
      described_class.save!(user, prompt: "[arcana:#{spell.id}]")

      expect(plan).to include(order: [hash_including(text: "Payday is in 3 days.")], show: ["| a | b |"])
    end

    it "runs only the person's own spells" do
      other = create(:spell, code: "x = Universal.return(\"secret\")::String")
      described_class.save!(user, prompt: "Before [arcana:#{other.id}] after")

      expect(plan[:order].pluck(:text)).to eq(["Before after"])
    end

    it "doesn't run a spell on a day its line isn't due" do
      spell = returning("x = Universal.return(\"hi\")::String")
      described_class.save!(user, prompt: "[arcana:#{spell.id}] {25%}")
      plan(rng: never)

      expect(spell.reload.cast_logs).to be_empty
    end
  end

  describe "in the briefing" do
    before {
      allow(WeatherService).to receive_messages(week_outlook: "Rain Mon", today_figures: { high: 70, low: 50 }, week_days: [])
    }

    it "leaves a part with no line out of the facts" do
      described_class.save!(user, prompt: "[chores]")

      expect(Familiar::BriefingFacts.build(user, chat)[:weather]).to eq({})
    end

    it "carries their lines where they wrote them, with the rule asking for it", :aggregate_failures do
      user.update!(familiar_prefs: { "briefing" => { "prompt" => "Get some exercise in today.\n[weather]" } })
      seed = Familiar::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Familiar::TodayBriefing::CUSTOM_HEADING}\nGet some exercise in today.\n\nWEATHER")
      expect(seed).to include(Familiar::TodayBriefing::WRITING_RULES[:custom])
    end

    it "says the day is clear when the weather is all there is", :aggregate_failures do
      # Today's figures are the only weather here, and they drop out late in the day.
      travel_to(Familiar::Day.at(user, hour: 9))
      allow(WeatherService).to receive_messages(week_outlook: "", today_figures: { notable: "Today: snow" })
      seed = Familiar::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Familiar::TodayBriefing::CLEAR_DAY}\n\nWEATHER")
    end

    it "says the day is clear before their lines when they are all there is", :aggregate_failures do
      described_class.save!(user, prompt: "Get some exercise in today.")
      seed = Familiar::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Familiar::TodayBriefing::CLEAR_DAY}\n\n#{Familiar::TodayBriefing::CUSTOM_HEADING}")
      expect(seed).not_to include(Familiar::TodayBriefing::EMPTY_DAY)
    end

    it "is absent, rule and all, on the default prompt" do
      seed = Familiar::TodayBriefing.seed(user, chat)

      expect(seed).not_to include(Familiar::TodayBriefing::CUSTOM_HEADING, Familiar::TodayBriefing::WRITING_RULES[:custom])
    end

    it "counts a line once the briefing goes out", :aggregate_failures do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)
      described_class.save!(user, prompt: "Stretch. {max 1 per week}")
      Familiar::TodayBriefing.post!(user, chat, source: :quick_action)

      expect(described_class.prefs(user.reload)["shown"].values).to eq([[Familiar::Day.today(user).iso8601]])
      expect(plan[:order]).to be_empty
    end

    it "puts what a spell asked to show under the reply, after the forecast" do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      seed = chat.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Write the Today.",
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => { "custom" => "Payday soon.", "show" => ["| Payday | 3 days |"] },
        }
      )
      Sidekiq::Testing.fake! {
        Familiar::Oracle::Turn.run!(seed, client: FakeFamiliarClient.new([{ text: "Good morning! Payday is close." }]))
      }

      reply = chat.messages.where(direction: :inbound).order(:id).last.body
      expect(reply).to end_with("Payday is close.\n\n| Payday | 3 days |")
    end
  end

  # Their briefing changed by talking to Familiar lands on the same prompt the
  # Briefing page edits.
  describe "the edit_briefing talent" do
    def run(payload)
      talent = Familiar::Talents[:edit_briefing]
      normalized, errors = Familiar::Talents.validate_payload(talent, payload)
      raise errors.join(", ") if errors.any?

      ctx = Familiar::TalentContext.new(user, conversation: chat)
      resolved = normalized.merge(talent[:confirm].call(normalized, ctx)[:resolved])
      resolved = JSON.parse(resolved.to_json).symbolize_keys
      talent[:execute].call(resolved, ctx).tap { user.reload }
    end

    it "adds a line after the ones already there" do
      run(add: "Remind them to get some exercise in. {25%}")

      expected = "#{described_class::DEFAULT_PROMPT}\nRemind them to get some exercise in. {25%}"
      expect(described_class.prompt(user)).to eq(expected)
    end

    it "swaps one line for another, and takes a part out", :aggregate_failures do
      described_class.save!(user, prompt: "[weather]\n[chores]\nRemind them to stretch.")
      run(remove: "stretch", add: "Remind them to go for a walk.")
      run(remove: "[weather]")

      expect(described_class.prompt(user)).to eq("[chores]\nRemind them to go for a walk.")
    end

    it "refuses braces it doesn't understand and asks for something to do", :aggregate_failures do
      expect { run(add: "Stretch. {often}") }.to raise_error(/don't know/)
      expect { run({}) }.to raise_error(/say what/)
    end

    it "lists their lines so a request naming one finds the talent" do
      described_class.save!(user, prompt: "[weather]\nNudge me to exercise. {25%}")

      line = Familiar::Talents.roster_line(Familiar::Talents[:edit_briefing], user)
      expect(line).to eq("Theirs: Nudge me to exercise. {25%}, [weather].")
    end
  end
end
