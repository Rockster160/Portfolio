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

  describe ".viewable" do
    it "shows a person their household's private recipes, and no other household's" do
      owner = create(:user)
      partner = create(:user)
      stranger = create(:user)
      household = create(:chore_household, owner_user: owner)
      [owner, partner].each { |person| person.update!(chore_household_id: household.id) }
      kept = described_class.create!(user: owner, title: "Teriyaki Chicken", public: false)

      expect(described_class.viewable(partner)).to include(kept)
      expect(described_class.viewable(stranger)).not_to include(kept)
      expect(described_class.viewable(nil)).not_to include(kept)
    end
  end

  describe "#instruction_blocks" do
    def blocks(text) = described_class.new(instructions: text).instruction_blocks

    it "makes each line a step, with or without a bullet or number" do
      text = "Preheat oven to 350 degrees\r\n* Combine the chicken\r\n2. Fill tortillas"
      expect(blocks(text)).to eq([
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
      text = "Cupcake Batter\n\nPreheat the oven.\n\n## Frosting\nBeat the cream cheese."
      expect(blocks(text)).to eq([
        { heading: "Cupcake Batter" },
        { step: "Preheat the oven.", tips: [] },
        { heading: "Frosting" },
        { step: "Beat the cream cheese.", tips: [] },
      ])
    end

    it "keeps `| a | b |` lines together as a table, titled by the line above it" do
      text = "Tenderloin: Temps and Times\r\n| Doneness | Temperature |\r\n|---|---|\r\n" \
        "| Rare | 120°F |\r\n| Medium | 135°F |\r\n\r\nSear hard."
      expect(blocks(text)).to eq([
        { heading: "Tenderloin: Temps and Times" },
        {
          rows:   [["Doneness", "Temperature"], ["Rare", "120°F"], ["Medium", "135°F"]],
          header: true,
        },
        { step: "Sear hard.", tips: [] },
      ])
    end

    it "makes a table with no `|---|` line all rows, and a blank line starts another" do
      text = "| Deep Dish | 425º | 15m |\n| Veggie | 425º | 12m |\n\n| Rolls | 350º | 9m |"
      expect(blocks(text)).to eq([
        { rows: [["Deep Dish", "425º", "15m"], ["Veggie", "425º", "12m"]], header: false },
        { rows: [["Rolls", "350º", "9m"]], header: false },
      ])
    end

    it "reads tab-separated lines as a table, its only all-words row as the header" do
      text = "Texture\tTemperature\nTender\t150°F (66°C)\nVery soft\t140°F (60°C)"
      expect(blocks(text)).to eq([
        {
          rows:   [
            ["Texture", "Temperature"],
            ["Tender", "150°F (66°C)"],
            ["Very soft", "140°F (60°C)"],
          ],
          header: true,
        },
      ])
    end

    it "runs a numbered step on to the next number, its bullets becoming tips" do
      text = "(Start the rice first)\n1)\nHeat the oil.\n\n2) Whisk the sauce.\n" \
        "* If it hasn't thickened, add cornstarch.\nIf too thick, add water.\n3. Serve."
      expect(blocks(text)).to eq([
        { step: nil, tips: ["(Start the rice first)"] },
        { step: "Heat the oil.", tips: [] },
        {
          step: "Whisk the sauce.",
          tips: ["If it hasn't thickened, add cornstarch. If too thick, add water."],
        },
        { step: "Serve.", tips: [] },
      ])
    end

    it "takes `=== x ===` and capitals as headings, with short lines under one as a list" do
      text = "===== Brownies =====\nMash the bananas.\nStir well\nFOR NAVAJO TACOS\n" \
        "Top with chili.\n\nNutrition Facts\n364 cal\n15g fat\n44g carbs"
      expect(blocks(text)).to eq([
        { heading: "Brownies" },
        { step: "Mash the bananas.", tips: [] },
        { step: "Stir well", tips: [] },
        { heading: "FOR NAVAJO TACOS" },
        { step: "Top with chili.", tips: [] },
        { heading: "Nutrition Facts" },
        { lines: ["364 cal", "15g fat", "44g carbs"] },
      ])
    end
  end

  describe "#ingredient_blocks" do
    it "groups the items under `#` lines and short lines ending in a colon" do
      recipe = described_class.new(
        ingredients: "### Marinade\n1/4 cup olive oil\n\nGlaze:\n* 2 tbsp honey\n•1 tbsp butter",
      )
      expect(recipe.ingredient_blocks).to eq([
        { heading: "Marinade" },
        { item: "1/4 cup olive oil" },
        { heading: "Glaze" },
        { item: "2 tbsp honey" },
        { item: "1 tbsp butter" },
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
