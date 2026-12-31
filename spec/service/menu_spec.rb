require "rails_helper"

RSpec.describe Menu do
  let(:user) { create(:user) }
  let(:owner) { Menu.owner(user) }

  def dish(name, course: :entree, effort: 2, meals: %w[dinner], ingredients: nil, sides: [])
    MenuDish.create!(
      user:        owner,
      name:        name,
      course:      course,
      effort:      effort,
      meals:       meals,
      ingredients: ingredients,
      side_groups: sides,
    )
  end

  describe Menu::Ingredients do
    it "reads the name out of an ingredient line" do
      expect(described_class.name_of("1/2c Grated Cheese, divided")).to eq("Grated Cheese")
      expect(described_class.name_of("2 tbsp Olive Oil")).to eq("Olive Oil")
      expect(described_class.name_of("* 1 lb ground beef (80/20)")).to eq("ground beef")
    end

    it "assumes an unstocked staple is on hand and an unstocked fresh thing isn't" do
      ingredients = described_class.new(user)
      expect(ingredients.on_hand?("Rice")).to be(true)
      expect(ingredients.on_hand?("Salmon")).to be(false)
      expect(ingredients.on_hand?("Frozen Broccoli")).to be(true)
      expect(ingredients.on_hand?("Ribeye steaks")).to be(false)
      expect(ingredients.on_hand?("Coconut milk")).to be(true)
      expect(ingredients.on_hand?("Chicken broth")).to be(true)
    end

    it "goes by the stock page when the ingredient is stocked" do
      list = List.create!(name: "Groceries")
      UserList.create!(user: user, list: list, is_owner: true)
      ListBuilder.create!(
        user:  user,
        list:  list,
        name:  "Pantry",
        items: [{ name: "Salmon", stock: 2 }, { name: "Rice", stock: 0 }],
      )
      ingredients = described_class.new(user)

      expect(ingredients.on_hand?("Salmon fillets")).to be(true)
      expect(ingredients.on_hand?("Rice")).to be(false)
      expect(ingredients.list_for("Rice")).to eq(list)
    end

    it "counts a marked ingredient by its mark until a stock page tracks it" do
      MenuIngredient.create!(user: owner, name: "Onion", assume: :always)
      MenuIngredient.create!(user: owner, name: "Saffron", assume: :never)
      MenuIngredient.create!(user: owner, name: "Salt", assume: :always)
      MenuIngredient.create!(user: owner, name: "Sea Salt", assume: :never)
      ingredients = described_class.new(user)

      expect(ingredients.on_hand?("Yellow Onions")).to be(true)
      expect(ingredients.on_hand?("Saffron threads")).to be(false)
      expect(ingredients.on_hand?("Kosher Salt")).to be(true)
      expect(ingredients.on_hand?("Flaky Sea Salt")).to be(false)

      list = List.create!(name: "Groceries")
      ListBuilder.create!(user: user, list: list, name: "Pantry", items: [{ name: "Saffron", stock: 1 }])
      expect(described_class.new(user).on_hand?("Saffron threads")).to be(true)
    end
  end

  describe Menu::Roller do
    it "picks one side from every group" do
      pilaf = dish("Pilaf", course: :side)
      veggies = dish("Veggies", course: :side)
      mashed = dish("Mashed Potatoes", course: :side)
      diced = dish("Diced Potatoes", course: :side)
      steak = dish("Steak", sides: [[pilaf.id, veggies.id], [mashed.id, diced.id]])

      pick = described_class.new(user, pantry: false).roll(:dinner)

      expect(pick.dish).to eq(steak)
      expect(pick.sides.length).to eq(2)
      expect([pilaf, veggies]).to include(pick.sides.first)
      expect([mashed, diced]).to include(pick.sides.last)
    end

    it "keeps to the energy that was set" do
      dish("Cereal", effort: 1)
      dish("Lasagna", effort: 3)
      roller = described_class.new(user, energy: :low, pantry: false, random: Random.new(1))

      picks = Array.new(40) { roller.roll(:dinner).dish.name }

      expect(picks.count("Cereal")).to be >= 36
    end

    it "pulls high and low now and then with no energy set" do
      dish("Cereal", effort: 1)
      dish("Tacos", effort: 2)
      dish("Lasagna", effort: 3)
      roller = described_class.new(user, pantry: false, random: Random.new(3))

      picks = Array.new(300) { roller.roll(:dinner).dish.name }.tally

      expect(picks["Tacos"]).to be > picks["Cereal"] + picks["Lasagna"]
      expect(picks["Cereal"]).to be_positive
      expect(picks["Lasagna"]).to be_positive
    end

    it "prefers what's on hand" do
      dish("Salmon", ingredients: "2 Salmon fillets")
      dish("Pasta", ingredients: "1 box Pasta")
      roller = described_class.new(user, random: Random.new(5))

      picks = Array.new(40) { roller.roll(:dinner) }

      expect(picks.count { |pick| pick.dish.name == "Pasta" }).to be >= 30
      expect(picks.find { |pick| pick.dish.name == "Salmon" }&.missing).to eq(["Salmon fillets"]).or(be_nil)
    end

    it "counts the plates a roll could give, and names the one when that's all" do
      rice = dish("Rice", course: :side, meals: [])
      veggies = dish("Veggies", course: :side, meals: [])
      salmon = dish("Salmon", sides: [[rice.id], [veggies.id]])
      dish("Steak", sides: [[rice.id, veggies.id]])
      dish("Pancakes", meals: %w[breakfast])
      roller = described_class.new(user, pantry: false)

      expect(roller.plates(:dinner)).to eq(count: 3, only: nil)
      expect(roller.plates(:lunch)).to eq(count: 0, only: nil)
      MenuDish.find_by(name: "Steak").destroy!
      expect(described_class.new(user, pantry: false).plates(:dinner)).to eq(
        count: 1,
        only:  { dish_id: salmon.id, side_ids: [rice.id, veggies.id] },
      )
    end

    it "only rolls entrées for the meal" do
      dish("Pancakes", meals: %w[breakfast])
      expect(described_class.new(user).roll(:dinner)).to be_nil
      expect(described_class.new(user).roll(:breakfast).dish.name).to eq("Pancakes")
    end
  end

  describe Menu::Plan do
    it "rolls a week of every meal in use and lists what to buy" do
      dish("Salmon", ingredients: "Salmon\nRice")
      dish("Eggs", meals: %w[breakfast], ingredients: "Eggs")
      plan = described_class.new(user)
      start = Date.new(2026, 12, 20)

      plan.roll_week!(start)

      expect(MenuMeal.where(user: owner).count).to eq(14)
      expect(plan.shopping(start...(start + 7)).pluck(:name)).to eq(["Salmon"])
    end

    it "drops a chosen side that isn't one the entrée offers" do
      rice = dish("Rice", course: :side)
      other = dish("Fries", course: :side)
      salmon = dish("Salmon", sides: [[rice.id]])

      row = described_class.new(user).save!(Date.current, :dinner, dish: salmon, side_ids: [rice.id, other.id])

      expect(row.side_ids).to eq([rice.id])
    end
  end

  describe ".meal_now" do
    it "is the meal for the time of day, among the ones in use" do
      dish("Eggs", meals: %w[breakfast])
      dish("Salmon")
      zone = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone

      expect(described_class.meal_now(user, at: zone.local(2026, 12, 21, 8))).to eq(:breakfast)
      expect(described_class.meal_now(user, at: zone.local(2026, 12, 21, 12))).to eq(:dinner)
      expect(described_class.meal_now(user, at: zone.local(2026, 12, 21, 19))).to eq(:dinner)
    end
  end
end

RSpec.describe Energy do
  let(:user) { create(:user) }

  it "is unset until something sets it today" do
    expect(described_class.current(user)).to be_nil
    described_class.set!(user, :high)
    expect(described_class.current(user)).to eq(3)
  end

  it "is set by a check-in that asks about energy" do
    summons = user.summonses.create!(
      question: "Check-in",
      options:  [{ type: :scale, question: "Energy", min: 0, max: 10 }],
    )
    summons.update!(response: { "Energy" => 2 })

    expect(described_class.current(user)).to eq(1)
  end

  it "takes a level added at either end without anything else changing" do
    levels = { 0 => :minimal, 1 => :low, 2 => :medium, 3 => :high, 4 => :extra_high }
    stub_const("Energy::LEVELS", levels)

    expect(described_class.level("extra high")).to eq(4)
    expect(described_class.level(0)).to eq(0)
    expect(described_class.from_scale(0, 0, 10)).to eq(0)
    expect(described_class.from_scale(10, 0, 10)).to eq(4)
    expect(described_class.choices.pluck(:label)).to eq(
      ["Minimal", "Low", "Medium", "High", "Extra high"],
    )
    expect(MenuDish.new(user: user, name: "Toast", effort: 0)).to be_valid
  end
end
