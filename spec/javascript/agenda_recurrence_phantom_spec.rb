require "rails_helper"

# Future occurrences of a recurring schedule are phantoms built in the browser,
# and the calendar draws them from the same attributes as a real row.
RSpec.describe "AgendaRecurrence phantoms (JS-side)" do
  let(:phantoms) { JsRunner.output("spec/javascript/agenda_phantom_runner.js", symbolize: true) }

  # The week and month banners turn `end-date` into the column a chip ends in,
  # so for an all-day phantom it is the LAST day, inclusive, as it is for a real
  # row (AgendaItem#presentation_attrs) and an optimistic one.
  describe "all-day end date" do
    it "ends a one-day all-day phantom on the day it starts" do
      single = phantoms[:single_day_all_day]

      expect(single[:"end-date"]).to eq(single[:"start-at"])
    end

    it "ends a three-day all-day phantom on its third day" do
      three = phantoms[:three_day_all_day]

      expect(three[:"end-date"]).to eq(three[:"start-at"] + (2 * 86_400))
    end

    it "leaves a timed phantom's end date at its end" do
      expect(phantoms[:timed][:"end-date"]).to eq(phantoms[:timed][:"end-at"])
    end
  end

  describe "travel" do
    it "inherits every nested metadata.travel field, so the travel band draws" do
      expect(phantoms[:full_travel_chain]).to include(
        "travel-minutes":       15,
        "resolved-address":     "13123 S 5600 W, Herriman, UT 84096",
        "travel-from":          "Home St",
        "travel-from-kind":     "home",
        "chain-predecessor-id": 99,
        "chain-successor-id":   100,
        "chain-prev-end-epoch": 1234,
        "leave-at-epoch":       5678,
        "arrive-early-minutes": 5,
      )
    end

    # It ends at 18:00 UTC, and the drive home is twelve minutes.
    it "works out its own arrival home from the schedule's mirrored minutes" do
      expect(phantoms[:return_home_baseline]).to include(
        "post-travel-minutes":  12,
        "post-arrive-at-epoch": Time.utc(2026, 6, 24, 18, 12).to_i,
      )
    end

    it "defaults to zero and blanks when the schedule has no metadata" do
      expect(phantoms[:no_metadata]).to include(
        "travel-minutes":       0,
        "resolved-address":     "",
        "travel-from":          "",
        "travel-from-kind":     "",
        "chain-predecessor-id": "",
        "chain-successor-id":   "",
        "chain-prev-end-epoch": "",
        "leave-at-epoch":       "",
      )
    end
  end
end
