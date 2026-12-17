require "rails_helper"

# Sending a recipe to the household's kitchen tablet: who it reaches, how long
# it's held for a tablet that isn't open, and which recipe a spoken name means.
RSpec.describe KitchenSend do
  let(:cook) { create(:user, username: "cook") }
  let(:partner) { create(:user, username: "partner") }
  let(:chili) { Recipe.create!(user: cook, title: "Chili", ingredients: "Beans", tags: []) }

  before do
    household = create(:chore_household, owner_user: cook)
    cook.update!(chore_household_id: household.id)
    partner.update!(chore_household_id: household.id)
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  def kitchen_of(user)
    KitchenBoard.new(user).page
  end

  describe ".send!" do
    it "reaches the kitchen signed in as anyone in the household, untagged recipe and all" do
      kitchen = kitchen_of(cook)

      sent = described_class.send!(user: partner, recipe: Recipe.create!(user: partner, title: "Tacos"))

      expect(described_class.pending(kitchen.reload).pluck("key")).to eq([sent[:key]])
      expect(sent[:recipe]).to include(title: "Tacos")
      expect(sent[:from]).to eq(partner.first_name.presence || "partner")
      expect(MonitorChannel).to have_received(:broadcast_to).with(
        cook, hash_including(id: :kitchen, data: { sent: sent })
      )
    end

    it "refuses when nobody in the household has a kitchen page" do
      expect { described_class.send!(user: cook, recipe: chili) }.to raise_error(
        described_class::Refused, /no kitchen tablet/
      )
    end

    it "refuses a recipe the sender can't see" do
      kitchen_of(cook)
      private_recipe = Recipe.create!(user: create(:user), title: "Secret", public: false)

      expect { described_class.send!(user: cook, recipe: private_recipe) }.to raise_error(described_class::Refused)
    end
  end

  it "stops holding a send once the tablet has it" do
    kitchen = kitchen_of(cook)
    first = described_class.send!(user: cook, recipe: chili)
    second = described_class.send!(user: cook, recipe: chili)

    described_class.taken!(kitchen, first[:key])

    expect(described_class.pending(kitchen.reload).pluck("key")).to eq([second[:key]])
  end

  it "drops a send no tablet took within the hold" do
    kitchen = kitchen_of(cook)
    described_class.send!(user: cook, recipe: chili)

    travel(described_class::HELD_FOR + 1.minute) {
      expect(described_class.pending(kitchen.reload)).to be_empty
    }
  end

  describe ".find_recipe" do
    before do
      chili
      Recipe.create!(user: cook, title: "Grandma's Lasagna")
      Recipe.create!(user: cook, title: "Chicken Pot Pie")
      Recipe.create!(user: cook, title: "Chicken Tikka")
    end

    it "finds a recipe by its title, part of it, or its words in any order" do
      expect(described_class.find_recipe(cook, "chili").title).to eq("Chili")
      expect(described_class.find_recipe(cook, "the lasagna recipe").title).to eq("Grandma's Lasagna")
      expect(described_class.find_recipe(cook, "pie pot").title).to eq("Chicken Pot Pie")
    end

    it "names the recipes a name could mean rather than guessing" do
      expect { described_class.find_recipe(cook, "chicken") }.to raise_error(
        described_class::Refused, /Chicken Pot Pie, Chicken Tikka/
      )
    end

    it "says so when nothing matches" do
      expect { described_class.find_recipe(cook, "souffle") }.to raise_error(described_class::Refused, /no recipe/)
    end
  end

  describe "the send_recipe_to_kitchen talent" do
    let(:talent) { Familiar::Talents[:send_recipe_to_kitchen] }
    let(:ctx) { Familiar::TalentContext.new(partner) }

    it "sends the named recipe and says so" do
      kitchen_of(cook)
      Recipe.create!(user: partner, title: "Lemon Bars")

      resolved = talent[:confirm].call({ recipe: "lemon bars" }, ctx)[:resolved]
      result = talent[:execute].call(resolved, ctx)

      expect(talent[:receipt].call(result, ctx)).to eq("Sent Lemon Bars to the kitchen 🍳")
      expect(described_class.pending(kitchen_of(cook)).first.dig("recipe", "title")).to eq("Lemon Bars")
    end

    it "refuses up front when there's no kitchen tablet" do
      Recipe.create!(user: partner, title: "Lemon Bars")

      expect { talent[:confirm].call({ recipe: "lemon bars" }, ctx) }.to raise_error(/no kitchen tablet/)
    end
  end
end
