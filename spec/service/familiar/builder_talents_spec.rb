require "rails_helper"

RSpec.describe "Familiar builder talents" do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }
  let(:shopping) { create(:list, name: "Shopping", user: user) }
  let!(:pantry) {
    ListBuilder.create!(
      user:  user,
      list:  shopping,
      name:  "Pantry",
      items: [{ name: "Eggs", img: "", stock: 2 }, { name: "Milk", img: "", stock: 1, low: 1 }],
    )
  }
  let!(:food) {
    MealBuilder.create!(
      user:  user,
      name:  "Food",
      items: [{ category: "Food", name: "Protein Shake", cal: 160, img: "", tag: "", alias: "Shake" }],
    )
  }

  def ctx
    Familiar::TalentContext.new(user, conversation: conversation)
  end

  def run(talent_name, payload)
    talent  = Familiar::Talents[talent_name]
    confirm = talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload.merge(confirm[:resolved] || {}), ctx)
  end

  def pantry_item(name) = pantry.reload.items.find { |item| item[:name] == name }

  describe "show_builder" do
    it "names every builder, and reads one's stock and another's calories", :aggregate_failures do
      expect(run(:show_builder, {})[:builders]).to contain_exactly(
        { name: "Pantry", kind: "Stock", items: 2, list: "Shopping" },
        { name: "Food", kind: "Meals", items: 1 },
      )

      result = run(:show_builder, { builder: "pantry" })
      expect(result[:items]).to eq([{ name: "Eggs", stock: 2 }, { name: "Milk", stock: 1, low: 1 }])
      expect(run(:show_builder, { builder: "Food" })[:items]).to eq(
        [{ name: "Protein Shake", category: "Food", calories: 160, alias: "Shake" }],
      )
    end

    it "reaches a builder on a list shared with them, and not someone else's" do
      other = create(:user)
      shopping.user_lists.create!(user: other)
      MealBuilder.create!(user: create(:user), name: "Snacks", items: [])

      expect(Familiar::Builders.summary(other).pluck(:name)).to eq(["Pantry"])
    end

    it "takes the page's kind, by its new name or its old one, for their only page of it", :aggregate_failures do
      ["my stock", "Stock", "list builder", "the List Builders"].each { |said|
        expect(run(:show_builder, { builder: said })[:builder]).to eq("Pantry")
      }
      ["Meals", "meal builder", "my food builder"].each { |said|
        expect(run(:show_builder, { builder: said })[:builder]).to eq("Food")
      }
      expect(run(:show_builder, { builder: "Food", kind: "meal" })[:builder]).to eq("Food")
      expect(run(:show_builder, { builder: "Food", kind: "Meals" })[:builder]).to eq("Food")
    end

    it "asks which page when they have more than one of the kind they named" do
      ListBuilder.create!(user: user, list: shopping, name: "Fridge", items: [])

      expect { run(:show_builder, { builder: "my stock" }) }.to raise_error(/more than one Stock page: Pantry and Fridge/)
    end
  end

  describe "add_builder_item" do
    it "puts a supply on a List Builder with its stock, and takes it back off on dispel", :aggregate_failures do
      result = run(:add_builder_item, { builder: "Pantry", item: "Softener Salt", stock: 0 })

      expect(pantry_item("Softener Salt")).to eq(name: "Softener Salt", img: "", stock: 0)
      expect(Familiar::Talents[:add_builder_item][:receipt].call(result, ctx)).to eq(
        "Added Softener Salt to Pantry (0 on hand) ✓",
      )

      Familiar::Reverter.call(result[:revert])
      expect(pantry_item("Softener Salt")).to be_nil
      expect(pantry.reload.items.length).to eq(2)
    end

    it "puts a food on a Meal Builder with its calories" do
      run(:add_builder_item, { builder: "Food", item: "Turkey Wrap", calories: 420, category: "lunch" })

      expect(food.reload.items.last).to include(name: "Turkey Wrap", cal: 420, category: "Lunch")
    end

    it "refuses a name already there, and fields the builder doesn't have", :aggregate_failures do
      expect { run(:add_builder_item, { builder: "Pantry", item: "eggs" }) }.to raise_error(/already on Pantry/)
      expect { run(:add_builder_item, { builder: "Pantry", item: "Rice", calories: 200 }) }.to raise_error(/no calories/)
      expect { run(:add_builder_item, { builder: "Food", item: "Rice", stock: 2 }) }.to raise_error(/no stock/)
      expect { run(:add_builder_item, { builder: "Garage", item: "Rice" }) }.to raise_error(/they have Pantry/)
    end
  end

  describe "edit_builder_item" do
    it "sets and moves stock, never below zero, and puts it back on dispel", :aggregate_failures do
      run(:edit_builder_item, { builder: "Pantry", item: "eggs", stock: 12 })
      expect(pantry_item("Eggs")[:stock]).to eq(12)

      result = run(:edit_builder_item, { builder: "Pantry", item: "Eggs", stock_change: -20 })
      expect(pantry_item("Eggs")[:stock]).to eq(0)

      Familiar::Reverter.call(result[:revert])
      expect(pantry_item("Eggs")[:stock]).to eq(12)
    end

    it "renames by alias on a Meal Builder and keeps a stock tapped in since on dispel", :aggregate_failures do
      result = run(:edit_builder_item, { builder: "Food", item: "shake", rename: "Chocolate Shake", calories: 180 })
      expect(food.reload.items.first).to include(name: "Chocolate Shake", cal: 180, alias: "Shake")

      Familiar::Reverter.call(result[:revert])
      expect(food.reload.items.first).to include(name: "Protein Shake", cal: 160)

      edit = run(:edit_builder_item, { builder: "Pantry", item: "Eggs", low: 3 })
      pantry.set_stock!("Milk", 4)
      Familiar::Reverter.call(edit[:revert])
      expect(pantry_item("Milk")[:stock]).to eq(4)
      expect(pantry_item("Eggs")).not_to have_key(:low)
    end
  end

  describe "remove_builder_item" do
    it "takes an item off and puts it back in its place on dispel", :aggregate_failures do
      result = run(:remove_builder_item, { builder: "Pantry", item: "Eggs" })
      expect(pantry.reload.items.pluck(:name)).to eq(["Milk"])

      Familiar::Reverter.call(result[:revert])
      expect(pantry.reload.items.pluck(:name)).to eq(["Eggs", "Milk"])
      expect(pantry_item("Eggs")[:stock]).to eq(2)
    end
  end

  it "puts the builders in the lists context by name" do
    builders = Familiar::Context.send(:lists, user)[:builders]

    expect(builders.pluck(:name)).to contain_exactly("Pantry", "Food")
  end
end
