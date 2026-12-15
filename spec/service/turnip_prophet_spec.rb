require "rails_helper"

RSpec.describe TurnipProphet do
  def chances(result)
    result["patterns"].to_h { |row| [row["name"], row["chance"]] }
  end

  it "gives each pattern its long-run share when nothing is known" do
    result = described_class.new.predict

    expect(chances(result)["Fluctuating"]).to be_within(1e-9).of(4530 / 13_082.0)
    expect(chances(result)["Large spike"]).to be_within(1e-9).of(3236 / 13_082.0)
    expect(chances(result)["Decreasing"]).to be_within(1e-9).of(1931 / 13_082.0)
    expect(chances(result)["Small spike"]).to be_within(1e-9).of(3385 / 13_082.0)
    expect(result["patterns"].first["name"]).to eq("Fluctuating")
    expect(result["pattern"]).to eq("")
  end

  it "follows last week's pattern into this week's odds" do
    result = described_class.new(buy: 100, previous: "decreasing").predict

    expect(chances(result)["Large spike"]).to be_within(1e-9).of(0.45)
    expect(chances(result)["Decreasing"]).to be_within(1e-9).of(0.05)
  end

  it "bounds a week bought at 100 by the rates each pattern can draw" do
    result = described_class.new(buy: 100).predict
    monday = result["days"].first

    # Small spike can open at 40% of the buy price; fluctuating at 140%.
    expect([monday["low"], monday["high"]]).to eq([40, 140])
    # The large spike's peak tops out at six times the buy price.
    expect(result["high"]).to eq(600)
  end

  it "settles on the pattern a full week of prices shows" do
    week = [90, 86, 82, 78, 140, 180, 550, 200, 130, 60, 55, 50]
    result = described_class.new(buy: 100, prices: week, previous: "Large spike").predict

    expect(result["pattern"]).to eq("Large spike")
    expect(result["patterns"].length).to eq(1)
    expect(result["days"].pluck("price")).to eq(week)
  end

  it "reads prices from a hash keyed by half-day, in any spelling" do
    keyed = described_class.new(buy: 100, prices: { "Mon AM" => 90, "tuesday_pm" => "78", "WED AM" => "" })
    listed = described_class.new(buy: 100, prices: [90, nil, nil, 78])

    expect(keyed.predict).to eq(listed.predict)
    expect(keyed.predict["days"][3]).to include("label" => "Tue PM", "low" => 78, "high" => 78)
  end

  it "tries every buy price when the buy price isn't known" do
    result = described_class.new(prices: [86, 83]).predict

    expect(result["buy"]).to be_nil
    expect(result["patterns"]).not_to be_empty
    expect(result["patterns"].sum { |row| row["chance"] }).to be_within(1e-9).of(1)
  end

  it "only considers a small spike in a first week of buying" do
    result = described_class.new(buy: 97, prices: [80], first_buy: true).predict

    expect(result["patterns"].pluck("name")).to eq(["Small spike"])
  end

  it "says so when no pattern can make the prices" do
    result = described_class.new(buy: 100, prices: [900]).predict

    expect(result["patterns"]).to eq([])
    expect(result["summary"]).to include("don't fit any pattern")
  end

  it "summarizes the odds and draws the range as a panel chart" do
    result = described_class.new(buy: 110, prices: [138]).predict

    expect(result["summary"].lines.first).to start_with("**")
    expect(result["summary"]).to include("bought at 110")
    series = result["chart"]["points"].group_by { |point| point["series"] }
    expect(series.keys).to eq(["Price", "High", "Low"])
    expect(series["High"].length).to eq(12)
    expect(series["Price"].first).to eq({ "x" => "Mon AM", "y" => 138, "series" => "Price" })
    expect(series["Price"].drop(1).pluck("y").uniq).to eq([nil])
  end

  it "gives each pattern the range it still allows" do
    result = described_class.new(buy: 110, prices: [138], previous: "Large spike").predict
    small = result["patterns"].find { |row| row["name"] == "Small spike" }

    expect([small["low"], small["high"]]).to eq([153, 220])
    expect(result["previous"]).to eq("Large spike")
  end

  it "lays the week out for a card, days named by date" do
    sunday = Date.new(2026, 12, 6)
    result = described_class.new(buy: 110, prices: [138], previous: "Large spike", week: sunday).predict
    prices, predictions, pattern = result["sections"]

    expect(result["title"]).to eq("Week 50, 2026")
    expect(prices["rows"].first).to eq(
      "label"  => "Sunday, 6 Dec",
      "inputs" => [{ "key" => "Buy", "value" => 110, "placeholder" => "Buy" }],
    )
    expect(prices["rows"][1]["inputs"].pluck("key", "value")).to eq([["Mon AM", 138], ["Mon PM", nil]])
    expect(predictions["rows"].first).to eq(
      "label" => "Fluctuating", "detail" => "Min: 99 – Max: 154", "value" => "93.2%",
    )
    expect(pattern["rows"].pluck("value")).to eq(["Unknown", "Large spike"])
    expect(result["chart"]["lines"]).to eq([{ "y" => 110, "color" => "#D2A679", "label" => "Bought at 110" }])
    expect(result["chart"]["ticks"]).to include("Mon AM" => "Mon")
  end
end
