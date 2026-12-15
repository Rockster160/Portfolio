require "rails_helper"

RSpec.describe "Record Running spell" do
  let(:user) { User.create!(username: "litter#{SecureRandom.hex(3)}", password: "password123") }
  let(:code) { File.read(Rails.root.join("tmp/record_running.arcana")) }

  def cast(payload)
    ::Arcana.cast(user, code, payload)
  end

  def rows
    key = ReadingKey.find_by(user: user, key: "hass.running.litter_box")
    key.readings.chronological.map { |row| [row.value, row.recorded_at.to_i] }
  end

  it "validates" do
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  it "records each start and stop under the device's key, at the time HASS saw it" do
    start = Time.zone.parse("2026-12-15T09:00:00-07:00")
    stop = start + 150
    cast(device_name: "Litter Box", running: true, pressed_at: start.iso8601)
    cast(device_name: "Litter Box", running: false, pressed_at: stop.iso8601)
    cast(device_name: "Litter Box", running: false, pressed_at: (stop + 60).iso8601)

    expect(ReadingKey.find_by(user: user, key: "hass.running.litter_box").kind).to eq("boolean")
    expect(rows.first(2)).to eq([[true, start.to_i], [false, stop.to_i]])
  end

  it "records nothing without a device or a running value" do
    cast(device_name: "", running: true, pressed_at: Time.current.iso8601)
    cast(device_name: "Litter Box", pressed_at: Time.current.iso8601)

    expect(ReadingKey.where(user: user)).to be_empty
  end
end
