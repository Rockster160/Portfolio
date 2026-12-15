require "rails_helper"

# The agenda row's travel band and leave-by marker, from the renderer's pure
# helpers. The agenda row and the details modal both draw from these.
RSpec.describe "Agenda item renderer (JS-side)" do
  let(:result) {
    JsRunner.output("spec/javascript/agenda_item_renderer_runner.js", symbolize: true)
  }

  # "Min early" lives on every item and defaults to 5, so an address added later
  # already has one; it's the band that only draws once there's somewhere to go.
  describe "the travel band" do
    let(:band) { result[:band] }

    it "draws nothing for a buffer with nowhere to be, or a meeting link" do
      expect(band[:no_location]).to include(visible: false, arriveMin: 0)
      expect(band[:url_location][:visible]).to be(false)
    end

    it "picks the setting up the moment an address is added, with nothing re-entered" do
      expect(band[:location_added]).to include(arriveMin: 5, visible: true)
    end

    it "leaves a measured drive alone, place or not" do
      expect(band[:drive_no_location]).to include(travelMin: 12, visible: true)
      expect(band[:both]).to include(travelMin: 12, arriveMin: 10, visible: true)
    end

    it "keeps an explicit nought at nought" do
      expect(band[:explicit_zero][:visible]).to be(false)
    end

    it "draws no buffer for a place they travel to by none, and keeps it for a walk" do
      expect(band[:travel_none][:visible]).to be(false)
      expect(band[:travel_walk][:arriveMin]).to eq(5)
    end
  end

  # A long drive, or an event after midnight, means leaving the day before: the
  # agenda shows a "Leave … for X" row on that earlier day.
  describe "leaving for it" do
    let(:leave) { result[:leave] }

    # Twelve minutes' drive plus five early is 1020 seconds before the start.
    it "leaves the drive plus the buffer before the start, and not at all without either" do
      expect(leave[:derive_visible]).to include(visible: true, leaveEpoch: 1_750_000_000 - 1020)
      expect(leave[:derive_no_band][:visible]).to be(false)
    end

    it "qualifies the day only when the leave lands earlier" do
      expect(leave[:suffix_same]).to eq("")
      expect(leave[:suffix_prev]).to eq(" (prev day)")
      expect(leave[:suffix_two]).to eq(" (2 days before)")
    end

    # diffItems keys on `id` but finds the node again by `data-item-id`, so the
    # two differing would rebuild the row on every tick.
    it "keys the marker on its own data-item-id, on the leave day, inert" do
      marker = leave[:marker]

      expect(marker[:id]).to eq("leave-1058-2025-06-15")
      expect(marker[:presentation_attrs][:"item-id"]).to eq(marker[:id])
      expect(marker).to include(
        start_at: 1_750_000_000 - 86_400,
        all_day:  false,
        editable: false,
        marker:   true,
      )
    end

    it "recognizes a marker by flag or by attr" do
      verdicts = leave.values_at(:is_marker_true, :is_marker_attrs, :is_marker_false)

      expect(verdicts).to eq([true, true, false])
    end
  end
end
