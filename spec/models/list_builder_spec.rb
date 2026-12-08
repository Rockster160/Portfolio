require "rails_helper"

RSpec.describe ListBuilder do
  let(:user) { FactoryBot.create(:user) }
  let(:builder) { described_class.new(user: user, list: FactoryBot.create(:list, user: user), name: "Drinks") }

  describe "how many a tap moves" do
    it "reads +N after the name, beside a low mark, and writes it back the same way" do
      builder.items = "Sprite Zero [20] +12 | 🥤 (41)\nMilk +1\nEggs"

      expect(builder.items).to eq([
        { name: "Sprite Zero", img: "🥤", stock: 41, low: 20, step: 12 },
        { name: "Milk", img: "", stock: 0 },
        { name: "Eggs", img: "", stock: 0 },
      ])
      expect(builder.listify_items).to eq("Sprite Zero [20] +12 | 🥤 (41)\nMilk\nEggs")
    end

    it "keeps a plus that belongs to the name" do
      builder.items = "Disney+"

      expect(builder.items).to eq([{ name: "Disney+", img: "", stock: 0 }])
    end
  end
end
