RSpec.describe Jil::Methods::MealBuilder do
  let(:user) { create(:user) }
  let!(:food) { MealBuilder.create!(user: user, name: "Food", items: []) }
  let!(:drink) { MealBuilder.create!(user: user, name: "Drink", items: []) }

  def add(category, name, calories)
    code = <<~JIL
      added = MealBuilder.add("#{category}", "#{name}", #{calories})::Boolean
    JIL
    Jil::Validator.validate!(code)
    Jil::Executor.call(user, code).ctx.dig(:vars, :added, :value)
  end

  it "puts it on the builder named for its category" do
    expect(add("drink", "Iced oat latte", 180)).to be(true)

    expect(drink.reload.items.sole).to include(category: "Drink", name: "Iced oat latte", cal: 180)
    expect(food.reload.items).to be_empty
  end

  it "falls back to Food for a category with no builder of its own" do
    add("Treat", "Churro", 250)

    expect(food.reload.items.sole).to include(category: "Treat", name: "Churro", cal: 250)
  end

  it "leaves one already there alone" do
    add("Food", "Boiled egg", 100)

    expect(add("Food", "boiled EGG", 90)).to be(true)
    expect(food.reload.items.sole).to include(name: "Boiled egg", cal: 100)
  end

  it "says no when there is nowhere to put it" do
    MealBuilder.where(user: user).delete_all

    expect(add("Food", "Boiled egg", 100)).to be(false)
  end

  describe "items" do
    def items(builder)
      code = <<~JIL
        listed = MealBuilder.items("#{builder}")::Array
      JIL
      Jil::Validator.validate!(code)
      Jil::Executor.call(user, code).ctx.dig(:vars, :listed, :value)
    end

    before {
      food.update!(items: "Food Boiled egg (90) 🥚\nFood Toast (85)")
      drink.update!(items: "Drink Iced oat latte (180)\nFood boiled EGG (70)")
    }

    it "lists every builder's items, each name once" do
      expect(items("")).to contain_exactly(
        include(name: "Boiled egg", category: "Food", cal: 90, alias: ""),
        include(name: "Toast", cal: 85),
        include(name: "Iced oat latte", category: "Drink", cal: 180),
      )
    end

    it "lists one builder's by its name" do
      expect(items("drink").pluck(:name)).to eq(["Iced oat latte", "boiled EGG"])
    end
  end

  describe "matching" do
    def matching(words)
      code = <<~JIL
        held = MealBuilder.matching("#{words}")::Hash
      JIL
      Jil::Validator.validate!(code)
      Jil::Executor.call(user, code).ctx.dig(:vars, :held, :value).to_h.symbolize_keys
    end

    before {
      food.update!(items: [
        { category: "Food", name: "Parmesan & Cracked Black Pepper Chicken Sausage", cal: 150 },
        { category: "Food", name: "Maple Brown Sugar Sausage", cal: 60 },
        { category: "Food", name: "Sausage Roll", cal: 160 },
        { category: "Food", name: "Honey Wheat Toast x2", alias: "Toast", cal: 220 },
        { category: "Food", name: "Cinnamon Toast", cal: 180 },
      ])
    }

    it "finds the one item holding every word, in any order and number" do
      expect(matching("Black Pepper Sausage")).to include(
        name: "Parmesan & Cracked Black Pepper Chicken Sausage",
        cal:  150,
      )
      expect(matching("sausages maple x4")).to include(name: "Maple Brown Sugar Sausage")
    end

    it "takes an item named exactly that, by name or alias, over others holding it" do
      expect(matching("sausage roll")).to include(name: "Sausage Roll")
      expect(matching("Toast")).to include(name: "Honey Wheat Toast x2")
    end

    it "finds nothing when several hold the words, or none do" do
      expect(matching("Sausage")).to eq({})
      expect(matching("Turkey Sausage")).to eq({})
      expect(matching("x4")).to eq({})
    end
  end
end
