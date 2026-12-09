require "rails_helper"

# What a person has asked their Today briefing to carry: its built-in parts,
# and a prompt of their own with Jil tasks run into it.
RSpec.describe Buddy::BriefingPrefs do
  let(:user) { create(:user) }
  let(:chat) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }

  def returning(code)
    create(:task, user: user, code: code)
  end

  describe ".save!" do
    it "keeps the prompt and only the parts it is told about", :aggregate_failures do
      described_class.save!(user, prompt: "  Count down to Friday.  ", parts: { weather: false, "jobs" => "0" })
      described_class.save!(user.reload, parts: { jobs: true })

      expect(described_class.prompt(user)).to eq("Count down to Friday.")
      expect(described_class.off(user)).to eq([:weather])
      expect(described_class.on?(user, :jobs)).to be(true)
    end

    it "leaves the rest of the person's Byte settings alone" do
      user.update!(byte_prefs: { "affirmation" => false })
      described_class.save!(user, prompt: "Hello")

      expect(user.reload.byte_affirmation?).to be(false)
    end

    it "refuses a part that isn't one and a prompt past the limit", :aggregate_failures do
      expect { described_class.save!(user, parts: { horoscope: false }) }.to raise_error(ArgumentError)
      expect {
        described_class.save!(user, prompt: "x" * (described_class::PROMPT_MAX + 1))
      }.to raise_error(ArgumentError)
    end
  end

  describe ".render" do
    it "puts what a task returns where its marker was" do
      task = returning("x = Global.return(\"Get some exercise in today.\")::String")
      described_class.save!(user, prompt: "Every morning:\n[jil:#{task.id}]\nThanks.")

      expect(described_class.render(user)).to eq(prompt: "Every morning:\nGet some exercise in today.\nThanks.", show: [])
    end

    it "leaves nothing behind when the task returns nothing" do
      task = returning("x = Global.return(\"\")::String")
      described_class.save!(user, prompt: "Start.\n\n[jil:#{task.id}]\n\nEnd.")

      expect(described_class.render(user)[:prompt]).to eq("Start.\n\nEnd.")
    end

    it "splits a Hash into the prompt and what is shown under the message" do
      task = returning(<<~JIL)
        h = Hash.new({
          p = Keyval.new("prompt", "Payday is in 3 days.")::Keyval
          s = Keyval.new("show", "| a | b |")::Keyval
        })::Hash
        x = Global.return(h)::Hash
      JIL
      described_class.save!(user, prompt: "[jil:#{task.id}]")

      expect(described_class.render(user)).to eq(prompt: "Payday is in 3 days.", show: ["| a | b |"])
    end

    it "runs only the person's own tasks" do
      other = create(:task, code: "x = Global.return(\"secret\")::String")
      described_class.save!(user, prompt: "Before [jil:#{other.id}] after")

      expect(described_class.render(user)[:prompt]).to eq("Before  after")
    end
  end

  describe "paragraphs" do
    before { described_class.save!(user, prompt: "Count down to Friday.\n\nNudge me to exercise.") }

    it "finds the one paragraph holding some words", :aggregate_failures do
      expect(described_class.paragraph!(user, "EXERCISE")).to eq("Nudge me to exercise.")
      expect { described_class.paragraph!(user, "weather") }.to raise_error(/nothing/)
      expect { described_class.paragraph!(user, "to") }.to raise_error(/more than one/)
    end

    it "reads parts by label or key" do
      expect(described_class.parts_from("Weather, plans & reminders", false)).to eq(weather: false, today: false)
    end
  end

  describe "in the briefing" do
    before {
      allow(WeatherService).to receive_messages(week_outlook: "Rain Mon", today_figures: { high: 70, low: 50 }, week_days: [])
    }

    it "leaves a part that's off out of the facts" do
      described_class.save!(user, parts: { weather: false })
      facts = Buddy::BriefingFacts.build(user, chat)

      expect(facts[:weather]).to eq({})
    end

    it "carries the prompt under its own heading with the rule asking for it", :aggregate_failures do
      task = returning("x = Global.return(\"Get some exercise in today.\")::String")
      described_class.save!(user, prompt: "[jil:#{task.id}]", parts: { weather: false })
      seed = Buddy::TodayBriefing.seed(user, chat)

      expect(seed).to include("#{Buddy::TodayBriefing::CUSTOM_HEADING}\nGet some exercise in today.")
      expect(seed).to include(Buddy::TodayBriefing::WRITING_RULES[:custom], Buddy::TodayBriefing::CLEAR_DAY)
      expect(seed).not_to include(Buddy::TodayBriefing::EMPTY_DAY)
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

    it "is absent, rule and all, without a prompt" do
      seed = Buddy::TodayBriefing.seed(user, chat)

      expect(seed).not_to include(Buddy::TodayBriefing::CUSTOM_HEADING, Buddy::TodayBriefing::WRITING_RULES[:custom])
    end
  end
end
