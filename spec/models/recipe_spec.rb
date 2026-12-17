require "rails_helper"

RSpec.describe Recipe do
  describe "#timer_list" do
    let(:recipe) { described_class.new(title: "Frozen Pizza") }

    def timers(text)
      recipe.timers = text
      recipe.timer_list.map { |timer| [timer.name, timer.seconds, timer.reminder] }
    end

    it "reads a name, an oven temperature and a length from each line" do
      expect(timers(<<~TIMERS)).to eq([
        Detroit Deep Dish: 425° 15m
        | Cauliflower Supreme | 425º | 14m |
        Air fryer 400F 1h 30m
        Brownies 375℉ 20 min
        Rolls 200°C 12m
        Rest - 10 minutes
      TIMERS
        ["Detroit Deep Dish", 900, "425°-15m"],
        ["Cauliflower Supreme", 840, "425°-14m"],
        ["Air fryer", 5400, "400°-1h30m"],
        ["Brownies", 1200, "375°-20m"],
        ["Rolls", 720, "200°C-12m"],
        ["Rest", 600, "10m"],
      ])
    end

    it "names a line with no name for the recipe, and skips a line with no length" do
      expect(timers("15m\nPreheat to 425°\n\n2 eggs 3 min")).to eq([
        ["Frozen Pizza", 900, "15m"],
        ["2 eggs", 180, "3m"],
      ])
    end
  end

  describe "#instruction_blocks" do
    def blocks(text) = described_class.new(instructions: text).instruction_blocks

    it "makes each line a step, with or without a bullet or number" do
      expect(blocks("Preheat oven to 350 degrees\r\n* Combine the chicken\r\n2. Fill tortillas")).to eq([
        { step: "Preheat oven to 350 degrees", tips: [] },
        { step: "Combine the chicken", tips: [] },
        { step: "Fill tortillas", tips: [] },
      ])
    end

    it "hangs a quoted line under the step above it, or on its own before any step" do
      expect(blocks("> Large flat pan with lid\n* Add butter.\n> Coat the rice.")).to eq([
        { step: nil, tips: ["Large flat pan with lid"] },
        { step: "Add butter.", tips: ["Coat the rice."] },
      ])
    end

    it "takes a # line, or a short line alone between blank lines, as a heading" do
      expect(blocks("Cupcake Batter\n\nPreheat the oven.\n\n## Frosting\nBeat the cream cheese.")).to eq([
        { heading: "Cupcake Batter" },
        { step: "Preheat the oven.", tips: [] },
        { heading: "Frosting" },
        { step: "Beat the cream cheese.", tips: [] },
      ])
    end
  end

  describe "#card_lines" do
    it "gives the kitchen card a row for every timer" do
      pizza = described_class.new(title: "Frozen Pizza", timers: "Deep Dish: 425° 15m\nRest 5m")
      rice = described_class.new(title: "Rice Pilaf", timers: "15m")

      expect(pizza.card_lines).to eq(["Deep Dish: 425°-15m", "Rest: 5m"])
      expect(rice.card_lines).to eq(["Rice Pilaf: 15m"])
    end
  end
end
