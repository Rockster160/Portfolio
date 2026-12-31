require "rails_helper"

RSpec.describe "Familiar menu and kitchen talents" do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def ctx
    Familiar::TalentContext.new(user, conversation: conversation)
  end

  def run(talent_name, payload)
    talent  = Familiar::Talents[talent_name]
    confirm = talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload.merge(confirm[:resolved] || {}), ctx)
  end

  describe "edit_menu_dish" do
    it "adds an entrée with side groups, making the sides it doesn't have" do
      result = run(
        :edit_menu_dish,
        { action: :add, name: "Steak", effort: :high, sides: "pilaf or veggies; mashed potatoes or diced potatoes" },
      )

      expect(result[:dish]).to include(
        name:        "Steak",
        effort:      :high,
        side_groups: ["pilaf or veggies", "mashed potatoes or diced potatoes"],
      )
      expect(Menu.dishes(user).where(course: :side).count).to eq(4)
    end

    it "reuses a side already on the menu and takes a removed one out of every group" do
      run(:edit_menu_dish, { action: :add, name: "Salmon", sides: "Pilaf or Veggies" })
      run(:edit_menu_dish, { action: :add, name: "Chicken", add_sides: "pilaf" })
      expect(Menu.dishes(user).where(course: :side).count).to eq(2)

      run(:edit_menu_dish, { action: :remove, name: "Pilaf" })

      expect(Menu.find_dish(user, "Salmon").side_groups.length).to eq(1)
      expect(Menu.find_dish(user, "Chicken").side_groups).to eq([])
    end
  end

  describe "plan_menu and show_menu" do
    before do
      run(:edit_menu_dish, { action: :add, name: "Steak", sides: "Pilaf or Veggies" })
    end

    it "keeps the dish and side they chose and reads it back" do
      run(:plan_menu, { dish: "steak", sides: "veggies", meal: :dinner })

      day = run(:show_menu, {})[:days].first
      expect(day[:meals]).to include(hash_including(meal: :dinner, dish: "Steak", sides: ["Veggies"]))
    end

    it "refuses a side that doesn't go with the entrée" do
      run(:edit_menu_dish, { action: :add, name: "Fries", course: :side })

      expect { run(:plan_menu, { dish: "steak", sides: "fries" }) }.to raise_error(ArgumentError, /isn't one of/)
    end

    it "plans a week" do
      run(:plan_menu, { scope: :week })

      expect(Menu.meals(user).count).to eq(7)
    end
  end

  it "marks an ingredient always on hand, and takes the mark off again" do
    result = run(:mark_ingredient, { name: "onions", assume: :always })

    expect(result[:marks]).to eq([{ name: "onions", assume: :always }])
    expect(Menu::Ingredients.new(user).on_hand?("Red Onion")).to be(true)

    run(:mark_ingredient, { name: "Onions", assume: :auto })
    expect(MenuIngredient.count).to eq(0)
  end

  it "sets today's energy" do
    run(:set_energy, { level: :low })

    expect(Energy.current(user)).to eq(1)
  end

  describe "kitchen" do
    before { KitchenBoard.new(user).page }

    it "adds a quick timer and reads it back" do
      run(:edit_kitchen, { action: :add_quick_timer, name: "Nuggets 400°", minutes: 12 })

      expect(run(:show_kitchen, {})[:quick_timers]).to include({ name: "Nuggets 400°", length: "12m" })
    end

    it "puts a recipe on the kitchen and reads the recipe" do
      Recipe.create!(user: user, title: "Chili", ingredients: "Beans\nTomatoes", tags: [])

      run(:edit_kitchen, { action: :add_recipe, recipe: "chili" })

      expect(run(:show_kitchen, {})[:recipes]).to eq(["Chili"])
      expect(run(:show_recipe, { recipe: "chili" })).to include(ingredients: "Beans\nTomatoes", on_kitchen: true)
    end

    it "shows a timer started for the kitchen on its board" do
      Sidekiq::Testing.fake! { run(:set_timer, { seconds: 600, label: "Pasta", kitchen: true }) }

      expect(KitchenBoard.new(user).timers).to contain_exactly(hash_including(name: "Pasta", owner: user.id))
    end
  end

  it "saves a recipe in their words" do
    run(:edit_recipe, { action: :add, recipe: "Cinnamon Toast", instructions: "* Toast it.", tags: "breakfast" })

    expect(Recipe.find_by(title: "Cinnamon Toast")).to have_attributes(instructions: "* Toast it.", tags: ["breakfast"])
  end
end
