require "rails_helper"

RSpec.describe Section do
  describe ".spoken" do
    let(:list) { create(:list) }
    let!(:very_high) { list.sections.create!(name: "Very High", color: "#EF4444") }
    let!(:high) { list.sections.create!(name: "High", color: "#F97316") }

    it "takes the exact name first, case and punctuation aside" do
      expect(list.sections.spoken("very high!")).to eq(very_high)
    end

    it "takes the section whose every word was said, preferring the most words" do
      expect(list.sections.spoken("High priority")).to eq(high)
      expect(list.sections.spoken("very high priority")).to eq(very_high)
    end

    it "matches nothing when no section's words were all said, or two fit equally" do
      list.sections.create!(name: "Low", color: "#888888")
      list.sections.create!(name: "Shelf", color: "#888888")

      expect(list.sections.spoken("priority")).to be_nil
      expect(list.sections.spoken("low shelf")).to be_nil
      expect(list.sections.spoken("")).to be_nil
    end
  end
end
