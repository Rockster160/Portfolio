require "rails_helper"

RSpec.describe ListBuilder do
  let(:user) { FactoryBot.create(:user) }
  let(:builder) { described_class.new(user: user, list: FactoryBot.create(:list, user: user), name: "Drinks") }

  describe "how many a tap moves" do
    it "reads +N and -N after the name, each its own, and writes them back the same way" do
      builder.items = "Sprite Zero [20] +12 | 🥤 (41)\nMilk +1\nEggs -6 +12\nRice -2"

      expect(builder.items).to eq([
        { name: "Sprite Zero", img: "🥤", stock: 41, low: 20, up: 12 },
        { name: "Milk", img: "", stock: 0 },
        { name: "Eggs", img: "", stock: 0, up: 12, down: 6 },
        { name: "Rice", img: "", stock: 0, down: 2 },
      ])
      expect(builder.listify_items).to eq("Sprite Zero [20] +12 | 🥤 (41)\nMilk\nEggs +12 -6\nRice -2")
    end

    it "keeps a dash that belongs to the name" do
      builder.items = "Coke Zero-Sugar\nX-2"

      expect(builder.items.pluck(:name)).to eq(["Coke Zero-Sugar", "X-2"])
    end

    it "keeps a plus that belongs to the name" do
      builder.items = "Disney+"

      expect(builder.items).to eq([{ name: "Disney+", img: "", stock: 0 }])
    end
  end

  describe "undoing a log that moved the stock" do
    before {
      builder.items = "Cherry Pepsi Zero (6)\nSprite Zero (0)"
      builder.save!
    }

    def log!(name)
      Interaction.open(user, source: :app, label: "log #{name}") {
        ActionEvent.create!(user: user, name: "Drink", notes: name, timestamp: Time.current, data: {})
        builder.adjust_stock!(name, -1)
      }
      Interaction.find_by!(label: "log #{name}")
    end

    def stock(name)
      builder.reload.item_named(name)[:stock]
    end

    it "puts back what the log took and keeps what changed since", :aggregate_failures do
      logged = log!("Cherry Pepsi Zero")
      builder.adjust_stock!("Cherry Pepsi Zero", 10)

      Dispel.revert!(logged)
      expect(stock("Cherry Pepsi Zero")).to eq(16)

      Dispel.recast(user)
      expect(stock("Cherry Pepsi Zero")).to eq(15)
    end

    it "puts back nothing when the stock was already empty" do
      logged = log!("Sprite Zero")
      builder.adjust_stock!("Sprite Zero", 3)

      Dispel.revert!(logged)

      expect(stock("Sprite Zero")).to eq(3)
    end
  end
end
