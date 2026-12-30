require "rails_helper"

# Adding to and changing a list. A placement naming one of the list's real
# SECTIONS (the coloured groupings) files the item there; anything else stays a
# plain category label.
RSpec.describe "Familiar list item talents" do
  let(:user) { create(:user) }
  let(:ctx)  { Familiar::TalentContext.new(user) }

  def run(name, payload)
    talent  = Familiar::Talents[name]
    confirm = talent[:confirm].call(payload, ctx)
    merged  = payload.merge(confirm[:resolved] || {})
    { confirm: confirm, label: talent[:label].call(merged, ctx), merged: merged, talent: talent }
  end

  describe "add_list_item with a real section" do
    let!(:list)    { create(:list, user: user, name: "Groceries") }
    let!(:section) { create(:section, list: list, name: "Harmon's") }

    it "resolves a matching section (case-insensitive) and files the item into it" do
      res = run(:add_list_item, { list: "Groceries", item: "sanitizer", section: "harmons" })

      expect(res[:merged][:section_id]).to eq(section.id)
      expect(res[:merged][:section_name]).to eq("Harmon's")
      expect(res[:label][:sub]).to include("Harmon's")

      res[:talent][:execute].call(res[:merged], ctx)
      item = list.list_items.reload.find { |i| i.name == "sanitizer" }
      expect(item.section_id).to eq(section.id)
      expect(item.category).to be_nil
    end

    # The older shape, still in the model's habits: `category` carrying the
    # placement. It resolves to the real section rather than a duplicate label.
    it "treats a category naming a real section as the section" do
      res = run(:add_list_item, { list: "Groceries", item: "sanitizer", category: "harmons" })

      expect(res[:merged][:section_id]).to eq(section.id)
      expect(res[:merged][:category]).to be_nil
    end

    it "keeps an unmatched placement as a plain label (no section)" do
      res = run(:add_list_item, { list: "Groceries", item: "milk", section: "back fridge" })

      expect(res[:merged]).not_to have_key(:section_id)
      expect(res[:label][:sub]).to include("back fridge")

      res[:talent][:execute].call(res[:merged], ctx)
      item = list.list_items.reload.find { |i| i.name == "milk" }
      expect(item.section_id).to be_nil
      expect(item.category).to eq("Back Fridge") # titleized by the model
    end

    # Where it goes on the list and who it's for are separate questions.
    it "carries a section and a category at the same time" do
      res = run(:add_list_item, { list: "Groceries", item: "Chicken salad", section: "Harmon's", category: "Mom" })

      expect(res[:merged][:section_name]).to eq("Harmon's")
      expect(res[:merged][:category]).to eq("Mom")
      expect(res[:label][:sub]).to include("Harmon's", "Mom")

      res[:talent][:execute].call(res[:merged], ctx)
      item = list.list_items.reload.find { |i| i.name == "Chicken salad" }
      expect(item.section_id).to eq(section.id)
      expect(item.category).to eq("Mom")
    end
  end

  describe "edit_list_item moving into a section" do
    let!(:list)    { create(:list, user: user, name: "Groceries") }
    let!(:section) { create(:section, list: list, name: "Dairy") }

    it "moves the item into the matched section and drops a category that was the placement" do
      item = list.list_items.create!(name: "milk", category: "Dairy")
      res  = run(:edit_list_item, { list: "Groceries", item: "milk", section: "dairy" })

      expect(res[:merged][:section_id]).to eq(section.id)

      res[:talent][:execute].call(res[:merged], ctx)
      expect(item.reload.section_id).to eq(section.id)
      expect(item.category).to be_nil
    end

    it "leaves a category that means something else alone" do
      item = list.list_items.create!(name: "milk", category: "Mom")
      res  = run(:edit_list_item, { list: "Groceries", item: "milk", section: "dairy" })

      res[:talent][:execute].call(res[:merged], ctx)
      expect(item.reload.section_id).to eq(section.id)
      expect(item.category).to eq("Mom")
    end
  end

  describe "a section named with extra words" do
    let!(:list)      { create(:list, user: user, name: "Go") }
    let!(:very_high) { create(:section, list: list, name: "Very High") }
    let!(:high)      { create(:section, list: list, name: "High") }

    it "moves the item into the section whose every word was said" do
      item = list.list_items.create!(name: "Roll of Food")
      res  = run(:edit_list_item, { list: "Go", item: "Roll of Food", section: "High priority" })

      res[:talent][:execute].call(res[:merged], ctx)
      expect(item.reload.section_id).to eq(high.id)
      expect(item.category).to be_nil
    end

    it "takes the section matching the most words" do
      res = run(:add_list_item, { list: "Go", item: "Tape", section: "very high priority" })

      expect(res[:merged][:section_id]).to eq(very_high.id)
    end

    it "never files a category label into a section sharing one of its words" do
      res = run(:add_list_item, { list: "Go", item: "Tape", category: "High shelf stuff" })

      expect(res[:merged]).not_to have_key(:section_id)
      expect(res[:merged][:category]).to eq("High shelf stuff")
    end
  end

  describe "the list on a row" do
    let!(:list) { create(:list, user: user, name: "Go") }
    let(:link)  { "[Go](#{Familiar::AppPages.url_for("/lists/#{list.id}")})" }

    it "links the list in an added item's receipt" do
      res    = run(:add_list_item, { list: "Go", item: "Tape" })
      result = res[:talent][:execute].call(res[:merged], ctx)

      expect(res[:talent][:receipt].call(result, ctx)).to eq("Added Tape to #{link} ✓")
    end

    it "links the list on a pending edit and in its receipt" do
      list.list_items.create!(name: "Tape")
      res = run(:edit_list_item, { list: "Go", item: "Tape", important: "true" })

      expect(res[:talent][:hint].call(res[:merged], ctx)).to eq({ tap: "On #{link}" })
      result = res[:talent][:execute].call(res[:merged], ctx)
      expect(res[:talent][:receipt].call(result, ctx)).to eq("Updated Tape on #{link} ✓")
    end
  end

  # Familiar::ListItemName tidies the spoken name before anything is drawn.
  describe "the name it files" do
    it "puts the tidied name on the row, the checkbox, and the record" do
      list = create(:list, user: user, name: "Groceries")
      list.list_items.create!(name: "Trail Mix")

      res = run(:add_list_item, { list: "Groceries", item: "a chicken salad for mom" })
      expect(res[:label][:title]).to eq("Chicken salad for mom")

      res[:talent][:execute].call(res[:merged], ctx)
      expect(list.list_items.reload.map(&:name)).to include("Chicken salad for mom")
    end
  end
end
