require "rails_helper"

RSpec.describe SocketChannel, type: :channel do
  let(:user) { create(:user) }
  let(:sources) { [] }

  before do
    stub_connection(current_user: user)
    # Watches the raw socket driver for pongs, which a stubbed connection has none of.
    allow_any_instance_of(described_class).to receive(:connection_watcher)
    allow(::Arcana).to receive(:invoke) { sources << Interaction.current&.source }
    subscribe(channel_id: "garage")
  end

  it "records a device's report as background, never as something a person did" do
    perform :receive, { "state" => "closed" }

    expect(sources).to eq(["webhook", "webhook"])
  end

  it "records a button press as the person's" do
    perform :receive, { "btn_id" => "busp" }

    expect(sources.last).to eq("app")
  end
end
