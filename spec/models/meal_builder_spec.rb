require "rails_helper"

RSpec.describe MealBuilder do
  let(:user) { create(:user) }
  let(:builder) { described_class.create!(user: user, name: "Food", items: []) }

  def added(name, cal)
    builder.add_item!(category: "Food", name: name, cal: cal)
    builder.reload.items.last.slice(:name, :cal)
  end

  describe "#add_item!" do
    it "adds one of something logged several at once" do
      expect(added("Sausage Roll x5", 800)).to eq(name: "Sausage Roll", cal: 160)
    end

    it "reads the count either side of the name", :aggregate_failures do
      expect(added("2x Taco", 450)).to eq(name: "Taco", cal: 225)
      expect(added("Donut ×3", 1000)).to eq(name: "Donut", cal: 333)
    end

    it "keeps a plate whole when it lists its parts" do
      expect(added("Fried Egg x3, White Toast x2", 820)).to eq(name: "Fried Egg x3, White Toast x2", cal: 820)
    end

    it "leaves a name with no count alone" do
      expect(added("Golden Curry and Rice", 780)).to eq(name: "Golden Curry and Rice", cal: 780)
    end

    it "doesn't list the single one twice" do
      added("Sausage Roll", 160)
      builder.add_item!(category: "Food", name: "Sausage Roll x2", cal: 320)

      expect(builder.reload.items.count { |item| item[:name] == "Sausage Roll" }).to eq(1)
    end
  end

  describe ".serving" do
    it "says more than one with a multiplier, less than one as a fraction", :aggregate_failures do
      expect(described_class.serving("Salami", 8)).to eq("Salami x8")
      expect(described_class.serving("Fries", 1.5)).to eq("Fries x1.5")
      expect(described_class.serving("Cashews", 0.25)).to eq("Cashews ¼")
      expect(described_class.serving("Trader Joe’s Unexpected Cheddar", 0.125)).to eq("Trader Joe’s Unexpected Cheddar ⅛")
      expect(described_class.serving("Pizza", 0.33)).to eq("Pizza ⅓")
      expect(described_class.serving("Pie", 0.1)).to eq("Pie 1/10")
    end

    it "leaves one of something as its name" do
      expect(described_class.serving("Banana", 1)).to eq("Banana")
    end
  end

  describe "#save_meal!" do
    let(:parts) {
      [
        { label: "Dill Pickle", calories: 10 },
        { label: "Salami x8", calories: 320 },
        { name: "Cashews ¼", cal: 190 },
      ]
    }

    it "saves the parts as one meal at their total" do
      expect(builder.save_meal!(category: "food", name: "Snack Plate", parts: parts)).to be(true)

      expect(builder.reload.items.sole).to include(
        category: "Food",
        name:     "Snack Plate",
        cal:      520,
        parts:    [
          { name: "Dill Pickle", cal: 10 },
          { name: "Salami x8", cal: 320 },
          { name: "Cashews ¼", cal: 190 },
        ],
      )
    end

    it "replaces a meal saved under the same name" do
      builder.save_meal!(category: "Food", name: "Snack Plate", parts: parts)
      builder.save_meal!(category: "Food", name: "snack plate", parts: parts.first(1))

      expect(builder.reload.items.sole).to include(name: "Snack Plate", cal: 10, parts: [{ name: "Dill Pickle", cal: 10 }])
    end

    it "leaves a plain item with that name alone" do
      builder.update!(items: [{ category: "Food", name: "Snack Plate", cal: 300 }])

      expect(builder.save_meal!(category: "Food", name: "Snack Plate", parts: parts)).to be(false)
      expect(builder.reload.items.sole).to eq(category: "Food", name: "Snack Plate", cal: 300)
    end

    it "keeps a meal's parts when the rows are edited as text" do
      builder.save_meal!(category: "Food", name: "Snack Plate", parts: parts)
      builder.update!(items: "Food Snack Plate (600) 🍽️\nFood Toast (85)")

      expect(builder.reload.items.first).to include(name: "Snack Plate", cal: 600, parts: be_present)
      expect(builder.items.last).not_to have_key(:parts)
    end
  end
end
