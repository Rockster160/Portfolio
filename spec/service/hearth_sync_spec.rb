require "rails_helper"

# When a press queued on a wall tablet happened, by the stamps it carries.
RSpec.describe HearthSync do
  let(:now) { Time.zone.parse("2026-12-16 18:00:00") }

  def stamp(at:, elapsed:, boot: "boot-1", trusted: true)
    { "at" => at.iso8601, "elapsed_ms" => elapsed, "boot_id" => boot, "trusted" => trusted }
  end

  describe ".pressed_at" do
    it "takes a trusted clock at its word, however long ago" do
      pressed = now - 3.days
      params = { client_pressed_at: stamp(at: pressed, elapsed: 1_000) }

      expect(described_class.pressed_at(params, now: now)).to eq(pressed)
    end

    it "never puts a press in the future" do
      params = { client_pressed_at: stamp(at: now + 1.hour, elapsed: 1_000) }

      expect(described_class.pressed_at(params, now: now)).to eq(now)
    end

    # A tablet that booted with a dead battery thinks it's 1970; the time it
    # had been on between the press and the send is still exact.
    it "places an untrusted press by the time between it and the send, from the server's clock" do
      params = {
        client_pressed_at: stamp(at: Time.zone.parse("1970-01-01"), elapsed: 10_000, trusted: false),
        client_sent_clock: stamp(at: Time.zone.parse("1970-01-01"), elapsed: 610_000, trusted: false),
      }

      expect(described_class.pressed_at(params, now: now)).to eq(now - 10.minutes)
    end

    it "counts an untrusted press as now when a reboot came between it and the send" do
      params = {
        client_pressed_at: stamp(at: now - 1.year, elapsed: 10_000, trusted: false),
        client_sent_clock: stamp(at: now - 1.year, elapsed: 5_000, boot: "boot-2", trusted: false),
      }

      expect(described_class.pressed_at(params, now: now)).to eq(now)
    end

    it "reads the bare time an older client sends, and nothing when there's nothing", :aggregate_failures do
      expect(described_class.pressed_at({}, legacy: (now - 1.hour).iso8601, now: now)).to eq(now - 1.hour)
      expect(described_class.pressed_at({}, now: now)).to be_nil
    end

    it "reads the stamps as a request's params hand them over" do
      params = ActionController::Parameters.new(client_pressed_at: stamp(at: now - 1.hour, elapsed: 1))

      expect(described_class.pressed_at(params, now: now)).to eq(now - 1.hour)
    end
  end

  describe ".first_press?" do
    it "lets a press through once per mutation id, and one with no id every time", :aggregate_failures do
      expect(described_class.first_press?("abc", kind: :spell)).to be(true)
      expect(described_class.first_press?("abc", kind: :spell)).to be(false)
      expect(described_class.first_press?("abc", kind: :ritual)).to be(true)
      expect(described_class.first_press?(nil, kind: :spell)).to be(true)
      expect(described_class.first_press?(nil, kind: :spell)).to be(true)
    end
  end
end
