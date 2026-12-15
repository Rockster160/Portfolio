require "rails_helper"

RSpec.describe LabelPrinter::Card do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }
  let(:label) { { kind: :address, id: nil, title: "Familiar Print Test", url: "rdjn.me/t/191" } }
  let(:message) { described_class.post!(user: user, conversation: conversation, label: label) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  it "counts each print and keeps the card open to print again", :aggregate_failures do
    2.times { described_class.printed!(message) }

    expect(message.reload.metadata["printed"]).to eq(2)
    expect(described_class.open?(message)).to be(true)
  end

  it "refuses a print on a card that's been closed" do
    described_class.close!(message)

    expect { described_class.printed!(message.reload) }.to raise_error(ArgumentError, /closed/)
  end

  it "links the address it shows, which is stored without its scheme" do
    expect(message.body).to include("[rdjn.me/t/191](https://rdjn.me/t/191)")
  end

  it "tells the familiar what the card was and how it went" do
    described_class.printed!(message)
    described_class.close!(message)

    expect(described_class.standin(message.reload)).to include(
      "Familiar Print Test",
      "https://rdjn.me/t/191",
      "closed after 1 printed",
    )
  end
end
