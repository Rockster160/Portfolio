require "rails_helper"

RSpec.describe Readings::Record do
  let(:user) { create(:user) }
  let(:start) { Time.zone.parse("2026-12-02 08:00") }

  def record(key, value, at)
    described_class.call(user, key, value, at: at)
  end

  def rows(key)
    ReadingKey.find_by!(user: user, key: key).readings.chronological.to_a
  end

  def rule(pattern, mode, threshold=nil)
    ReadingRule.create!(user: user, pattern: pattern, mode: mode, threshold: threshold)
  end

  it "keeps every reading when no rule covers the key" do
    3.times { |minute| record("phone.battery", 80, start + minute.minutes) }

    expect(rows("phone.battery").map(&:value)).to eq([80.0, 80.0, 80.0])
  end

  it "extends the open row while a changed rule sees the same value" do
    rule("phone.charging", :changed)
    record("phone.charging", true, start)
    record("phone.charging", true, start + 5.minutes)
    record("phone.charging", false, start + 9.minutes)

    first, second = rows("phone.charging")
    expect([first.value, first.recorded_at, first.last_seen_at, first.count]).to eq(
      [true, start, start + 5.minutes, 2],
    )
    expect([second.value, second.recorded_at]).to eq([false, start + 9.minutes])
  end

  it "compares a delta against the open row so a slow drift still opens a new row" do
    rule("tesla.tire_pressure", :delta, 0.05)
    [2.90, 2.88, 2.86, 2.84].each_with_index { |bar, index|
      record("tesla.tire_pressure.front_left", bar, start + index.hours)
    }

    expect(rows("tesla.tire_pressure.front_left").map(&:value)).to eq([2.90, 2.84])
  end

  it "lets the most specific pattern win" do
    rule("tesla", :every)
    rule("tesla.odometer", :delta, 1)
    record("tesla.odometer", 1000.2, start)
    record("tesla.odometer", 1000.6, start + 1.minute)
    record("tesla.charge", 80, start)
    record("tesla.charge", 80, start + 1.minute)

    expect(rows("tesla.odometer").length).to eq(1)
    expect(rows("tesla.charge").length).to eq(2)
  end

  it "holds a place within the distance as one span" do
    rule("tesla.location", :distance, 150)
    home = [40.48049, -111.99816]
    record("tesla.location", home, start)
    record("tesla.location", [40.48055, -111.99820], start + 1.hour)
    record("tesla.location", [40.5000, -111.9000], start + 2.hours)

    first, second = rows("tesla.location")
    expect([first.value, first.last_seen_at]).to eq([home, start + 1.hour])
    expect(second.value).to eq([40.5, -111.9])
  end

  it "does not count a sample sent again with its original time" do
    rule("tesla.tire_pressure", :delta, 0.5)
    record("tesla.tire_pressure.front_left", 38.8, start)
    record("tesla.tire_pressure.front_left", 38.8, start)
    record("tesla.tire_pressure.front_left", 38.8, start)

    expect(rows("tesla.tire_pressure.front_left").map(&:count)).to eq([1])
  end

  it "stores a value older than the open row as its own row without moving the span" do
    rule("bank.total", :changed)
    record("bank.total", 100, start)
    record("bank.total", 100, start - 1.day)

    expect(rows("bank.total").map(&:recorded_at)).to eq([start - 1.day, start])
    open = ReadingKey.find_by!(key: "bank.total").open_reading
    expect([open.recorded_at, open.last_seen_at]).to eq([start, start])
  end

  it "fixes a key's kind on its first value and refuses another kind" do
    record("phone.battery", "85", start)

    expect(ReadingKey.find_by!(key: "phone.battery")).to be_kind_number
    expect { record("phone.battery", "85%", start + 1.minute) }.to raise_error(
      Readings::Invalid,
      /holds number values/,
    )
  end

  it "records nothing for a missing value but keeps a real false" do
    expect(record("phone.battery", nil, start)).to be_nil
    expect(record("phone.battery", " ", start)).to be_nil
    expect(record("tesla.location", { action: :arrived, lat: nil, lng: nil }, start)).to be_nil
    record("phone.charging", false, start)

    expect(ReadingKey.pluck(:key)).to eq(["phone.charging"])
    expect(rows("phone.charging").map(&:value)).to eq([false])
  end

  it "refuses a key that isn't lowercase words joined by dots" do
    expect { record("Tesla Tires", 1, start) }.to raise_error(Readings::Invalid, /lowercase/)
    expect(ReadingKey.count).to eq(0)
  end

  describe "a rule's range and spike" do
    def limits(pattern, **limits)
      ReadingRule.create!(user: user, pattern: pattern, mode: :delta, threshold: 2, **limits)
    end

    it "drops a number outside the range and leaves the open row as it was" do
      limits("hass.humidity", minimum: 0, maximum: 100)
      record("hass.humidity.main", 40, start)

      expect(record("hass.humidity.main", -124, start + 1.minute)).to be_nil
      record("hass.humidity.main", 40.5, start + 2.minutes)

      expect(rows("hass.humidity.main").map { |row| [row.value, row.last_seen_at] }).to eq(
        [[40.0, start + 2.minutes]],
      )
    end

    it "ignores a jump the next report doesn't repeat" do
      limits("hass.temperature", spike: 15)
      record("hass.temperature.desk", 68, start)
      record("hass.temperature.desk", 20, start + 1.minute)
      record("hass.temperature.desk", 68.5, start + 2.minutes)

      expect(rows("hass.temperature.desk").map(&:value)).to eq([68.0])
      expect(ReadingKey.find_by!(key: "hass.temperature.desk").pending).to be_nil
    end

    it "keeps a jump the next report agrees with, from when it began" do
      limits("hass.temperature", spike: 15)
      record("hass.temperature.garage", 68, start)
      record("hass.temperature.garage", 30, start + 1.minute)
      record("hass.temperature.garage", 31, start + 5.minutes)

      spans = rows("hass.temperature.garage").map { |row|
        [row.value, row.recorded_at, row.last_seen_at]
      }
      expect(spans).to eq(
        [[68.0, start, start], [30.0, start + 1.minute, start + 5.minutes]],
      )
    end

    it "holds a second jump when the first one wasn't repeated" do
      limits("hass.temperature", spike: 15)
      record("hass.temperature.desk", 68, start)
      record("hass.temperature.desk", 20, start + 1.minute)
      record("hass.temperature.desk", 100, start + 2.minutes)

      expect(rows("hass.temperature.desk").map(&:value)).to eq([68.0])
      expect(ReadingKey.find_by!(key: "hass.temperature.desk").pending["value"]).to eq(100.0)
    end

    it "never holds back a yes or no" do
      ReadingRule.create!(user: user, pattern: "device", mode: :changed, spike: 1, minimum: 5)
      record("device.phone.charging", true, start)
      record("device.phone.charging", false, start + 1.minute)

      expect(rows("device.phone.charging").map(&:value)).to eq([true, false])
    end
  end
end
