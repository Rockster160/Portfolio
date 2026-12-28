require "rails_helper"

RSpec.describe "edit_event talent" do
  let(:user)   { create(:user) }
  let(:ctx)    { Familiar::TalentContext.new(user) }
  let(:talent) { Familiar::Talents[:edit_event] }
  let!(:meal) {
    user.action_events.create!(
      name:      "Food",
      notes:     "Rice Pilaf ⅓, Salmon",
      timestamp: 1.hour.ago,
      data:      { "Items" => { "Salmon" => 300, "Rice Pilaf ⅓" => 250 }, "Calories" => 550 },
    )
  }

  before { allow(ActionEventNotifier).to receive(:notify) }

  def edit!(arguments)
    payload, errors = Familiar::Talents.validate_payload(talent, arguments.deep_stringify_keys, zone: "UTC")
    raise errors.join("; ") if errors.any?

    resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
    [talent[:label].call(resolved, ctx), talent[:execute].call(resolved, ctx)]
  end

  it "corrects what a meal was, moving its total with the items", :aggregate_failures do
    label, = edit!(
      id:    meal.id,
      notes: "Rice Pilaf ⅔, Salmon",
      data:  { Items: { "Salmon" => 300, "Rice Pilaf ⅔" => 500 } },
    )

    meal.reload
    expect(meal.notes).to eq("Rice Pilaf ⅔, Salmon")
    expect(meal.data).to eq("Items" => { "Salmon" => 300, "Rice Pilaf ⅔" => 500 }, "Calories" => 800)
    expect(label[:sub]).to include("Calories → 800")
  end

  it "takes the items as a list of names and calories too" do
    edit!(id: meal.id, data: { Items: [{ name: "Salmon", Calories: 300 }, { name: "Rice Pilaf ⅔", Calories: 500 }] })

    expect(meal.reload.data).to eq("Items" => { "Salmon" => 300, "Rice Pilaf ⅔" => 500 }, "Calories" => 800)
  end

  it "keeps a total that was given, and the measurements it wasn't told about" do
    edit!(id: meal.id, data: { Calories: 780 })

    expect(meal.reload.data).to eq("Items" => { "Salmon" => 300, "Rice Pilaf ⅓" => 250 }, "Calories" => 780)
  end

  describe "a meal changed from what's on their Meals page" do
    before { MealBuilder.create!(user: user, name: "Food", items: []) }

    def resolve(said, data, called: [])
      output, = Familiar::Oracle::Turn.resolve_call(
        talent,
        { name: :edit_event, arguments: { "id" => meal.id, "data" => data } },
        user:         user,
        conversation: nil,
        said:         said,
        called:       Set.new(called),
      )
      output.is_a?(String) ? JSON.parse(output) : output.deep_stringify_keys
    end

    it "isn't changed until the Meals page has been read", :aggregate_failures do
      result = resolve("That was 5 scrambled eggs on white toast x2", { "Calories" => 650 })

      expect(result["status"]).to eq("failed")
      expect(result["error"]).to include("show_builder")
    end

    it "is changed once the page has been read, or when they gave the count", :aggregate_failures do
      items = { "Items" => { "Scrambled Eggs x5" => 500 } }

      expect(resolve("That was 5 scrambled eggs", items, called: [:show_builder])["status"]).not_to eq("failed")
      expect(resolve("Make it 780 calories", { "Calories" => 780 })["status"]).not_to eq("failed")
    end
  end
end
