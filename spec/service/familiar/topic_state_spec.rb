require "rails_helper"

# Short-term lore with a topic attached.
#
# History was already everything since `familiar_recap_at`, cut by Familiar::Compactor
# on SIZE and ELAPSED TIME. Both are facts about how long the transcript is;
# neither is a fact about what it's about. This is the missing axis, and it
# doesn't touch either — the verbatim messages stay exactly as they were.
RSpec.describe Familiar::TopicState do
  let(:user)  { User.me }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

  def say(body, direction: :outbound, meta: {})
    convo.messages.create!(
      user: user, direction: direction, state: :delivered, body: body, metadata: meta,
    )
  end

  def exchange(lines)
    lines.each_with_index { |line, i| say(line, direction: i.even? ? :outbound : :inbound, meta: i.even? ? {} : { "kind" => "familiar" }) }
  end

  def stub_client(text)
    fake = FakeFamiliarClient.new([{ text: text }])
    allow(Familiar::Oracle::Client).to receive(:new).and_return(fake)
    fake
  end

  let(:greenhouse) {
    [
      "I want to sort out the greenhouse before autumn",
      "What's the state of it now?",
      "The glazing is cracked on the north side and there's no power out there",
      "Power first, then glazing?",
      "Probably. I'd want a heated propagation bench eventually",
      "Then the run of power decides where the bench goes.",
    ]
  }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  describe "settling a topic" do
    it "writes down what the conversation is currently on" do
      exchange(greenhouse)
      stub_client("They're planning a greenhouse refit before autumn, power first then glazing.")

      described_class.settle!(convo)

      expect(convo.reload.familiar_topic).to include("greenhouse")
      expect(convo.familiar_topic_at).to be_present
    end

    # Three messages is an exchange, not a topic — and a lower bar would mean a
    # model call on someone saying hello and being answered.
    it "does not reach for a model on an exchange too short to be a topic" do
      exchange(greenhouse.first(3))
      expect(Familiar::Oracle::Client).not_to receive(:new)

      expect(described_class.settle!(convo)).to be_nil
    end

    it "clears a stale topic when the conversation stops having one" do
      convo.update_columns(familiar_topic: "the greenhouse refit", familiar_topic_at: 1.hour.ago)
      exchange(["what's for dinner", "Pasta?", "sure", "Nice.", "ok", "Cool."])
      stub_client(described_class::NONE)

      described_class.settle!(convo)

      expect(convo.reload.familiar_topic).to be_nil
    end
  end

  describe "what counts as a change" do
    it "leaves a live topic alone rather than re-distilling it every turn" do
      convo.update_columns(familiar_topic: "planning the greenhouse refit, power then glazing")
      exchange(greenhouse)
      expect(Familiar::Oracle::Client).not_to receive(:new)

      expect(described_class.settle!(convo)).to be_nil
    end

    it "notices when the conversation has moved somewhere else entirely" do
      convo.update_columns(familiar_topic: "planning the greenhouse refit, power then glazing")
      exchange(greenhouse)
      exchange(["did the parcel turn up", "It did, this morning.", "great", "Want it opened?"])
      stub_client("They're checking on a delivery that arrived this morning.")

      described_class.settle!(convo)

      expect(convo.reload.familiar_topic).to include("delivery")
    end

    # A topic in the prompt is what the reply reaches for its vocabulary from,
    # so only the person's own words count as evidence it is still live.
    describe "the companion's own words" do
      it "does not keep a topic alive by echoing it" do
        convo.update_columns(familiar_topic: "whether Byte can add items to the Before Bed list on a recurring schedule")
        exchange(greenhouse)
        say("what features would make you more useful?")
        say(
          "Smarter recurring rituals, and clearer lookups so I stop guessing about what's already on a list.",
          direction: :inbound, meta: { "kind" => "familiar" },
        )
        stub_client("They're asking what would make the companion more useful.")

        described_class.settle!(convo)

        expect(convo.reload.familiar_topic).to include("more useful")
      end

      it "still holds when THEY are the ones staying on it" do
        convo.update_columns(familiar_topic: "whether Byte can add items to the Before Bed list on a recurring schedule")
        exchange(greenhouse)
        say("did the recurring list thing ever run?")
        say("Not yet, no.", direction: :inbound, meta: { "kind" => "familiar" })
        expect(Familiar::Oracle::Client).not_to receive(:new)

        expect(described_class.settle!(convo)).to be_nil
      end

      # Three machine messages in a row used to satisfy a tail of four while
      # nobody had said a word, which is what made the tail worth re-counting
      # in the half that is evidence.
      it "is not moved on by a run of omens and forms nobody typed" do
        convo.update_columns(familiar_topic: "whether Byte can add items to the Before Bed list on a recurring schedule")
        exchange(greenhouse)
        say("is the recurring list bit sorted?")
        say("Not yet.", direction: :inbound, meta: { "kind" => "familiar" })
        say("🚙 Leave by 10:55am for Serenity.", direction: :inbound, meta: { "kind" => "familiar" })
        say("➡️ Time to go - Serenity.", direction: :inbound, meta: { "kind" => "familiar" })
        say("Who did: Puppy Down?", direction: :inbound, meta: { "kind" => "familiar_reply" })
        expect(Familiar::Oracle::Client).not_to receive(:new)

        expect(described_class.settle!(convo)).to be_nil
      end
    end

    # A compaction knows the exchange is about to leave Familiar's view, so it is
    # the last moment the topic can be captured at all.
    it "settles regardless when the caller already knows the stretch is over" do
      convo.update_columns(familiar_topic: "planning the greenhouse refit, power then glazing")
      exchange(greenhouse)
      stub_client("They settled on running power before reglazing.")

      expect(described_class.settle!(convo, over: true)).to include("power")
    end
  end

  describe "the prompt block" do
    it "is nil for a thread with no topic, so it costs nothing" do
      expect(described_class.block_for(convo)).to be_nil
    end

    it "leaves out a topic settled on an earlier day, which is not what they're on now" do
      convo.update_columns(familiar_topic: "whether to keep the 8am reminder", familiar_topic_at: 1.day.ago)

      expect(described_class.block_for(convo)).to be_nil
    end

    it "carries the topic into the real system prompt" do
      convo.update_columns(familiar_topic: "planning the greenhouse refit")

      expect(Familiar::Personality.for(user, conversation: convo)).to include("planning the greenhouse refit")
    end
  end

  describe "resilience" do
    it "leaves the stored topic alone when the model call fails" do
      convo.update_columns(familiar_topic: "the greenhouse refit")
      exchange(greenhouse)
      exchange(["did the parcel turn up", "It did.", "great", "Want it opened?"])
      allow(Familiar::Oracle::Client).to receive(:new).and_return(FakeFamiliarClient.new([{ error: "rate limited" }]))

      described_class.settle!(convo)

      expect(convo.reload.familiar_topic).to eq("the greenhouse refit")
    end

    it "skips hidden seeds and chips when reading the stretch" do
      exchange(greenhouse)
      say("hidden seed", meta: { "hidden" => true, "kind" => "familiar_invocation" })
      fake = stub_client("They're planning a greenhouse refit.")

      described_class.settle!(convo)

      expect(fake.calls.first.input.first[:content]).not_to include("hidden seed")
    end
  end
end
