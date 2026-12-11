require "rails_helper"

RSpec.describe TerminalLookout do
  let(:user) { User.me }
  let(:lookout_id) { "abc-123" }

  # Test env cache is :null_store — swap in a real in-memory store so the
  # register → dispatch round-trip actually persists.
  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(::MonitorChannel).to receive(:broadcast_to)
  end

  describe ".register + .dispatch" do
    it "broadcasts a hit when a later invocation matches the attunement" do
      described_class.register(user, lookout_id, "hass-sensor:location:doorbell")

      described_class.dispatch(user, :"hass-sensor", { location: "doorbell" })

      expect(::MonitorChannel).to have_received(:broadcast_to).with(
        user,
        hash_including(id: :"terminal-lookout", type: :hit, lookout_id: lookout_id, scope: "hass-sensor")
      )
    end

    it "does not broadcast for another scope, a payload the filter misses, or another user" do
      described_class.register(user, lookout_id, "hass-sensor:location:doorbell")

      described_class.dispatch(user, :email, { from: "doorbell" })
      described_class.dispatch(user, :"hass-sensor", { location: "garage" })
      described_class.dispatch(FactoryBot.create(:user), :"hass-sensor", { location: "doorbell" })

      expect(::MonitorChannel).not_to have_received(:broadcast_to)
    end
  end

  describe ".unregister" do
    it "stops the lookout from matching" do
      described_class.register(user, lookout_id, "hass-sensor:location:doorbell")
      described_class.unregister(user, lookout_id)

      described_class.dispatch(user, :"hass-sensor", { location: "doorbell" })

      expect(::MonitorChannel).not_to have_received(:broadcast_to)
    end
  end

  describe "lease expiry" do
    it "drops a lookout whose lease has lapsed" do
      described_class.register(user, lookout_id, "hass-sensor:location:doorbell")

      travel_to((described_class::LEASE + 5).seconds.from_now) do
        described_class.dispatch(user, :"hass-sensor", { location: "doorbell" })
      end

      expect(::MonitorChannel).not_to have_received(:broadcast_to)
    end

    it "keeps the lookout alive across a heartbeat" do
      described_class.register(user, lookout_id, "hass-sensor:location:doorbell")

      travel_to((described_class::LEASE - 5).seconds.from_now) do
        described_class.heartbeat(user, lookout_id)
      end
      travel_to((described_class::LEASE + 5).seconds.from_now) do
        described_class.dispatch(user, :"hass-sensor", { location: "doorbell" })
      end

      expect(::MonitorChannel).to have_received(:broadcast_to).once
    end
  end

  describe "dispatch bail" do
    it "is a no-op with an empty registry" do
      expect { described_class.dispatch(user, :"hass-sensor", { location: "doorbell" }) }.not_to raise_error
      expect(::MonitorChannel).not_to have_received(:broadcast_to)
    end
  end
end
