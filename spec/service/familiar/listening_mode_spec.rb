require "rails_helper"

RSpec.describe Familiar::ListeningMode do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  def spoken(text, session: "session-1", addressed: nil)
    convo.messages.create!(
      user:      user,
      direction: :outbound,
      state:     :sent,
      body:      text,
      metadata:  { voice: session, addressed: addressed }.compact,
    )
  end

  it "keeps the mode for the session that set it" do
    spoken("put everything I say on my Todo list")
    described_class.set!(convo, instruction: "Add each message to the Todo list", label: "Todo list")

    glance = described_class.glance(convo.reload, spoken("eggs"))

    expect(glance).to include(spoken: true, listening_mode: "Add each message to the Todo list")
  end

  it "is over once a new session starts" do
    spoken("put everything I say on my Todo list")
    described_class.set!(convo, instruction: "Add each message to the Todo list", label: "Todo list")

    glance = described_class.glance(convo.reload, spoken("eggs", session: "session-2"))

    expect(glance).not_to have_key(:listening_mode)
  end

  it "keeps a session's mode away from a typed message" do
    spoken("put everything I say on my Todo list")
    described_class.set!(convo, instruction: "Add each message to the Todo list", label: "Todo list")
    typed = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "hi")

    expect(described_class.glance(convo.reload, typed)).to eq({})
    expect(described_class.block({})).to be_nil
  end

  it "reaches a typed message when the mode was typed" do
    convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Todo mode")
    described_class.set!(convo, instruction: "Add each message to the Todo list", label: "Todo list")
    typed = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "eggs")

    expect(described_class.glance(convo.reload, typed)).to eq(listening_mode: "Add each message to the Todo list")
  end

  it "marks a message said to Familiar by name" do
    glance = described_class.glance(convo, spoken("turn the lights on", addressed: true))

    expect(glance).to include(said_your_name: true)
  end

  it "tells Familiar a spoken message is a transcript, naming the pet it may mishear" do
    block = described_class.block({ spoken: true }, name: "Moss")

    expect(block).to include("speech-to-text transcript", "for Moss")
  end

  it "ends when asked" do
    spoken("put everything I say on my Todo list")
    described_class.set!(convo, instruction: "Add each message to the Todo list", label: "Todo list")

    expect(described_class.clear!(convo)).to include("label" => "Todo list")
    expect(described_class.current(convo.reload)).to be_nil
  end
end
