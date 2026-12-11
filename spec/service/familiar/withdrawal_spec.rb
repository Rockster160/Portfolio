require "rails_helper"

RSpec.describe Familiar::Withdrawal do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)
  end

  def say(text, voice: "session-1")
    MessageIntake.call(
      user:         user,
      conversation: convo,
      body:         text,
      metadata:     { source: "web", voice: voice },
    )
  end

  def replies
    convo.messages.inbound.where("metadata ->> 'in_reply_to' IS NOT NULL")
  end

  describe "intake" do
    it "lets a spoken message going to a turn be taken back" do
      message = say("add eggs to the shopping list")

      expect(described_class.withdraw!(message)).to be(true)
      expect(message.reload.metadata["hidden"]).to be(true)
    end

    it "keeps a typed message" do
      message = say("add eggs to the shopping list", voice: nil)

      expect(described_class.withdraw!(message)).to be(false)
      expect(message.reload.metadata["hidden"]).to be_nil
    end

    it "keeps a spoken message that was already acted on when it arrived" do
      allow(Familiar::Timers).to receive(:quick_set!)
      message = say("5m pasta")

      expect(described_class.withdraw!(message)).to be(false)
    end
  end

  describe "racing the turn" do
    it "never runs a turn for a message taken back while it waited" do
      message = say("what's on today")
      described_class.withdraw!(message)

      expect(Familiar::Oracle::Turn).not_to receive(:run!)
      expect(Familiar::TurnDispatcher.deliver!(message)).to be(false)
    end

    it "stands down mid-turn without a reply when taken back first" do
      message = say("add eggs to the shopping list")
      client = FakeFamiliarClient.new([{ text: "Added eggs." }])
      allow(client).to(receive(:stream).and_wrap_original { |original, **kwargs, &block|
        described_class.withdraw!(message)
        original.call(**kwargs, &block)
      })

      expect(Familiar::Oracle::Turn.run!(message, client: client)).to be(false)
      expect(replies.where("metadata ->> 'hidden' IS DISTINCT FROM 'true'")).to be_empty
    end

    it "refuses once the turn has answered" do
      message = say("how are you")
      Familiar::Oracle::Turn.run!(message, client: FakeFamiliarClient.new([{ text: "Good, you?" }]))

      expect(described_class.withdraw!(message)).to be(false)
      expect(message.reload.metadata["hidden"]).to be_nil
    end
  end

  it "leaves a withdrawn message out of what the model reads" do
    first = say("add eggs")
    described_class.withdraw!(first)
    again = say("add eggs and milk")

    said = strings_in(Familiar::Oracle::History.build(convo, upto: again))

    expect(said.grep(/add eggs and milk/)).not_to be_empty
    expect(said.grep(/\badd eggs\z/)).to be_empty
  end

  def strings_in(value)
    case value
    when Hash   then value.values.flat_map { |v| strings_in(v) }
    when Array  then value.flat_map { |v| strings_in(v) }
    when String then [value.strip]
    else []
    end
  end
end
