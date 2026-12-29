RSpec.describe Arcana::Runes::MealBuilder do
  let(:user) { create(:user) }
  let!(:food) { MealBuilder.create!(user: user, name: "Food", items: []) }
  let!(:drink) { MealBuilder.create!(user: user, name: "Drink", items: []) }

  def add(category, name, calories)
    code = <<~ARCANA
      added = MealBuilder.add("#{category}", "#{name}", #{calories})::Boolean
    ARCANA
    Arcana::Validator.validate!(code)
    ::Arcana.cast(user, code).ctx.dig(:vars, :added, :value)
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
      code = <<~ARCANA
        listed = MealBuilder.items("#{builder}")::Array
      ARCANA
      Arcana::Validator.validate!(code)
      ::Arcana.cast(user, code).ctx.dig(:vars, :listed, :value)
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
    def matching(words, typed=nil)
      call = typed ? %("#{words}", "#{typed}") : %("#{words}")
      code = <<~ARCANA
        held = MealBuilder.matching(#{call})::Hash
      ARCANA
      Arcana::Validator.validate!(code)
      ::Arcana.cast(user, code).ctx.dig(:vars, :held, :value).to_h.symbolize_keys
    end

    before {
      food.update!(items: [
        { category: "Food", name: "Parmesan & Cracked Black Pepper Chicken Sausage", cal: 150 },
        { category: "Food", name: "Maple Brown Sugar Sausage", cal: 60 },
        { category: "Food", name: "Sausage Roll", cal: 160 },
        { category: "Food", name: "Honey Wheat Toast x2", alias: "Toast", cal: 220 },
        { category: "Food", name: "Cinnamon Toast", cal: 180 },
        { category: "Food", name: "Rice Pilaf ⅓", cal: 250 },
        { category: "Food", name: "Rice Pilaf ½", cal: 375 },
        { category: "Food", name: "Rice Pilaf ⅔", cal: 500 },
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

    it "tells several apart by the size in what they typed", :aggregate_failures do
      expect(matching("Pilaf", "Black Pepper Sausage x3 Pilaf ⅔")).to include(name: "Rice Pilaf ⅔", cal: 500)
      expect(matching("Pilaf", "Black Pepper Sausage x3 Pilaf")).to eq({})
      expect(matching("Pilaf")).to eq({})
    end
  end

  describe "serving" do
    it "reads a count under one as a fraction" do
      code = <<~ARCANA
        said = MealBuilder.serving("Cashews", 0.25)::String
      ARCANA
      Arcana::Validator.validate!(code)

      expect(::Arcana.cast(user, code).ctx.dig(:vars, :said, :value)).to eq("Cashews ¼")
    end
  end

  describe "meals" do
    def run(code, var)
      Arcana::Validator.validate!(code)
      ::Arcana.cast(user, code).ctx.dig(:vars, var, :value)
    end

    def save(name)
      run(
        <<~ARCANA,
          rows = Array.new({
            one = Hash.new({
              oneName = Hash.keyval("label", "Dill Pickle")::Keyval
              oneCal = Hash.keyval("calories", 10)::Keyval
            })::Hash
            two = Hash.new({
              twoName = Hash.keyval("label", "Salami x8")::Keyval
              twoCal = Hash.keyval("calories", 320)::Keyval
            })::Hash
          })::Array
          saved = MealBuilder.saveMeal("Food", "#{name}", rows)::Boolean
        ARCANA
        :saved,
      )
    end

    it "saves rows as a meal and finds it again by name, any case" do
      expect(save("Snack Plate")).to be(true)

      found = run(%(found = MealBuilder.meal("snack plate")::Hash\n), :found).to_h.with_indifferent_access
      expect(found).to include(name: "Snack Plate", category: "Food", cal: 330)
      expect(found[:items]).to eq("Dill Pickle" => 10, "Salami x8" => 320)
    end

    it "finds no meal for a plain item or a name with none" do
      food.update!(items: [{ category: "Food", name: "Toast", cal: 85 }])

      expect(run(%(found = MealBuilder.meal("toast")::Hash\n), :found)).to eq({})
      expect(run(%(found = MealBuilder.meal("nothing")::Hash\n), :found)).to eq({})
    end
  end
end
