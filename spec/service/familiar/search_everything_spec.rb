require "rails_helper"

RSpec.describe Familiar::SearchEverything do
  let(:user) { create(:user) }
  let(:list) { create(:list, name: "Pharmacy", user: user) }

  before do
    household = ChoreHousehold.create!(name: "Ours", owner_user: user)
    user.update!(chore_household_id: household.id)
    create(:chore, created_by_user: user, chore_household: household, name: "Vitamins")
    ActionEvent.create!(user: user, name: "Vitamins", timestamp: 1.day.ago)
    create(:list_item, list: list, name: "Vitamins")
  end

  def kinds(groups)
    groups.pluck(:kind)
  end

  it "puts one name found in several kinds in front of the model side by side" do
    groups = described_class.call(user: user, query: "vitamins")

    expect(kinds(groups)).to include(:chores, :events, :list_items)
    expect(groups.find { |group| group[:kind] == :list_items }[:hits].first).to include("Vitamins", "Pharmacy")
  end

  it "names the talents that act on each kind" do
    groups = described_class.call(user: user, query: "vitamins")

    expect(groups.find { |group| group[:kind] == :events }[:acts_with]).to include(:log_event)
  end

  it "never points at a talent the person isn't offered" do
    offered = Familiar::Talents.offered(user: user).reject { |talent| talent[:name] == :complete_chore }
    allow(Familiar::Talents).to receive(:offered).and_return(offered)

    chores = described_class.call(user: user, query: "vitamins").find { |group| group[:kind] == :chores }

    expect(chores[:acts_with]).not_to include(:complete_chore)
  end

  it "reaches recipes and games, each with the talent that acts on it" do
    Recipe.create!(user: user, title: "Vitamin Smoothie", ingredients: "kale")
    user.game_plays.create!(name: "Vitamin Rush", client_uuid: SecureRandom.uuid, status: :finished)

    groups = described_class.call(user: user, query: "vitamin").index_by { |group| group[:kind] }

    expect(groups[:recipes][:acts_with]).to eq([:send_recipe_to_kitchen])
    expect(groups[:recipes][:hits].first).to include("Vitamin Smoothie")
    expect(groups[:games][:acts_with]).to eq([:search_events])
  end

  it "counts every matching game and each winner's wins, past the few hits shown" do
    7.times { |index|
      user.game_plays.create!(
        name:         "Catan",
        client_uuid:  SecureRandom.uuid,
        status:       :finished,
        started_at:   (index + 1).days.ago,
        players:      [{ "name" => "Whit" }, { "name" => "Rocco" }],
        winner_names: [index >= 5 ? "Whit" : "Rocco"],
      )
    }

    games = described_class.call(user: user, query: "whit").find { |group| group[:kind] == :games }

    expect(games[:hits].length).to eq(described_class::PER_GROUP)
    expect(games[:hits].join).not_to include("won by Whit")
    expect(games[:tally]).to eq(played: 7, wins: { "Rocco" => 5, "Whit" => 2 })
  end

  it "lists a calendar item once, in the rows its talents take" do
    agenda = Agenda.create!(user: user, name: "Mine")
    at = 3.days.from_now
    AgendaItem.create!(
      agenda:   agenda,
      name:     "Vitamins pickup",
      kind:     :event,
      status:   :confirmed,
      start_at: at,
      end_at:   at + 30.minutes,
    )

    agenda_groups = described_class.call(user: user, query: "vitamins").select { |group| group[:kind] == :agenda }

    expect(agenda_groups.length).to eq(1)
    expect(agenda_groups.first[:label]).to eq("Calendar")
  end

  it "comes back empty when nothing is called that" do
    expect(described_class.call(user: user, query: "zebra saddle")).to eq([])
  end
end
