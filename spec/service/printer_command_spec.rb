require "rails_helper"

RSpec.describe PrinterCommand do
  let(:user) { create(:user) }
  let(:base) { "http://hass.local:8123" }

  before do
    allow(Dispel::Devices::Hass).to receive(:connection).and_return(nil)
    allow(Dispel::Devices::Hass).to receive(:connection).with(user).and_return([base, {}])
  end

  def bodies(service)
    requests = []
    stub_request(:post, "#{base}/api/services/#{service}").to_return { |request|
      requests << JSON.parse(request.body, symbolize_names: true)
      { status: 200, body: "[]" }
    }
    requests
  end

  it "starts the preheat script without waiting for the printer to connect" do
    sent = bodies("script/turn_on")

    expect(described_class.command(user, "preheat")).to eq("Pre-heating your printer")
    expect(sent).to eq([{ entity_id: "script.octoprint_preheat" }])
  end

  it "cools and homes through their scripts", :aggregate_failures do
    cooled = bodies("script/octoprint_cool")
    homed = bodies("script/octoprint_home")

    expect(described_class.command(user, "cool")).to eq("Cooling your printer")
    expect(described_class.command(user, "home")).to eq("Homing printer head")
    expect(cooled.size).to eq(1)
    expect(homed.size).to eq(1)
  end

  it "jogs there and back in order" do
    sent = bodies("script/octoprint_jog")

    expect(described_class.command(user, "move up and down 5")).to eq("Moving the print head up and down 5mm")
    expect(sent).to eq([{ z: 5 }, { z: -5 }])
  end

  it "uses a household member's Home Assistant when the asker has none" do
    partner = create(:user)
    allow(user).to receive(:chore_household_user_ids).and_return([partner.id])
    allow(Dispel::Devices::Hass).to receive(:connection).with(user).and_return(nil)
    allow(Dispel::Devices::Hass).to receive(:connection).with(partner).and_return([base, {}])
    sent = bodies("script/octoprint_home")

    described_class.command(user, "home")

    expect(sent.size).to eq(1)
  end

  it "says so when Home Assistant isn't set up" do
    allow(Dispel::Devices::Hass).to receive(:connection).with(user).and_return(nil)

    expect { described_class.command(user, "preheat") }.to raise_error(described_class::Unreachable, /isn't set up/)
  end

  it "says so when Home Assistant can't be reached" do
    stub_request(:post, "#{base}/api/services/script/turn_on").to_timeout

    failure = /Couldn't reach the printer/
    expect { described_class.command(user, "preheat") }.to raise_error(described_class::Unreachable, failure)
  end
end
