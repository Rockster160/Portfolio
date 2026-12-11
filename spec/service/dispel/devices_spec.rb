require "rails_helper"

RSpec.describe Dispel::Devices do
  let(:user) { create(:user) }

  describe Dispel::Devices::Hass do
    let(:base) { "http://10.0.0.5:8123" }
    let(:headers) { { "Authorization" => "Bearer secret" } }
    let(:states) { { "fan.office" => { "state" => "off", "attributes" => { "friendly_name" => "Office Fan" } } } }
    let(:posted) { [] }

    before {
      allow(RestClient::Request).to receive(:execute) { |args|
        entity = args[:url].split("/").last
        instance_double(RestClient::Response, body: states.fetch(entity).to_json)
      }
      allow(RestClient).to receive(:post) { |url, body, _headers| posted << [url, JSON.parse(body)] }
      user.crystals.set(:local_ip, "10.0.0.5")
      user.crystals.set(:envs, { hass: { auth: "secret" } })
    }

    def press(service, data)
      Interaction.open(user, source: :words, label: "turn the fan on") {
        described_class.around(user, "POST", "#{base}/api/services/fan/#{service}", data, headers) {
          states["fan.office"] = { "state" => "on", "attributes" => { "friendly_name" => "Office Fan", "percentage" => 100 } }
        }
      }
    end

    it "records what it was before and puts it back on a dispel", :aggregate_failures do
      press(:turn_on, { "entity_id" => "fan.office" })

      expect(Dispel.call(user)).to eq("Reverted turn the fan on")
      expect(posted).to eq([["#{base}/api/services/fan/turn_off", { "entity_id" => "fan.office" }]])
    end

    it "keeps a fan someone has changed since" do
      press(:turn_on, { "entity_id" => "fan.office" })
      states["fan.office"] = { "state" => "off", "attributes" => { "friendly_name" => "Office Fan" } }

      expect(Dispel.call(user)).to eq("Couldn't revert turn the fan on. Kept the Office Fan, changed since")
      expect(posted).to be_empty
    end

    it "records nothing for a fan that was already where it was sent" do
      states["fan.office"] = { "state" => "on", "attributes" => { "friendly_name" => "Office Fan", "percentage" => 100 } }
      press(:turn_on, { "entity_id" => "fan.office" })

      expect(Dispel.call(user)).to eq("Nothing to dispel")
    end

    it "calls a script one-way" do
      Interaction.open(user, source: :words, label: "watch crunchyroll") {
        described_class.around(user, "POST", "#{base}/api/services/script/turn_on", { "entity_id" => "script.watch_app" }, headers) { nil }
      }

      expect(Dispel.call(user)).to eq("Reverted watch crunchyroll. The watch app script can't be taken back")
    end
  end

  describe Dispel::Devices::Tesla do
    let(:car) { instance_double(TeslaControl, cached_vehicle_data: { climate: { hvac_on: true } }) }

    before { allow(TeslaControl).to receive(:me).and_return(car) }

    it "turns the climate back off after starting it" do
      Interaction.open(user, source: :words, label: "start the car") {
        described_class.around(:auto_conditioning_start, {}, { climate: { hvac_on: false } }) { true }
      }
      expect(car).to receive(:off_car)

      expect(Dispel.call(user)).to eq("Reverted start the car")
    end
  end
end
