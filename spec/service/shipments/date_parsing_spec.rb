require "rails_helper"

# A carrier's date with no year or week on it, read against today in the
# person's zone rather than the server's clock.
RSpec.describe Shipments::DateParsing do
  subject(:parser) { Class.new { include Shipments::DateParsing }.new }

  def on(local, &)
    zone = Time.find_zone("America/Denver")
    Time.use_zone(zone) { travel_to(zone.parse(local), &) }
  end

  it "takes a weekday as the next one, today included", :aggregate_failures do
    on("2026-11-12 18:00") {
      expect(parser.arrival_date_from("Arriving Monday")).to eq(Date.new(2026, 11, 16))
      expect(parser.arrival_date_from("Arriving Thursday")).to eq(Date.new(2026, 11, 12))
      expect(parser.arrival_date_from("Arriving Wednesday")).to eq(Date.new(2026, 11, 18))
    }
  end

  it "takes a month and day early in the new year as next year's" do
    on("2026-12-28 10:00") {
      expect(parser.arrival_date_from("Arriving January 3")).to eq(Date.new(2027, 1, 3))
    }
  end

  it "keeps a promised day that has just gone by, for a package running late" do
    on("2026-12-06 10:00") {
      expect(parser.arrival_date_from("Arriving December 5")).to eq(Date.new(2026, 12, 5))
    }
  end
end
