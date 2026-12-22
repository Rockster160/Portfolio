require "rails_helper"

RSpec.describe QuestBoard do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:hooks) {
    [
      { on: :complete, kind: :invocation, invoke: "remove-item name:Turnips" },
      { on: :complete, kind: :event, name: "Turnip Price", notes: "AM {Price}" },
    ]
  }
  let(:board) {
    user.quest_boards.create!(name: "Animal Crossing", data: {
      settings:  { resetHour: 6 },
      updatedAt: 1_797_871_407_921,
      items:     [
        { id: "qam", name: "Turnip Prices AM", reset: :daily, target: { mode: :fixed, value: 1 }, hooks: hooks },
        { id: "qweek", name: "Weekly Shop", reset: :weekly, target: { mode: :fixed, value: 3 }, hooks: [] },
        { id: "qauto", name: "Every Talk", reset: :daily, target: { mode: :auto }, hooks: [] },
      ],
      counts:    {},
      log:       [],
    }.deep_stringify_keys)
  }
  let(:event) {
    user.action_events.create!(name: "Turnip Price", notes: "AM 92", data: { values: { Price: 92 } })
  }

  # Monday the 21st, 9:43 AM in Denver.
  before { travel_to(Time.utc(2026, 12, 21, 16, 43)) }

  describe "#mark_done!" do
    it "ticks the quest off for the game day, with an entry the board can undo" do
      board.mark_done!("turnip prices am", event: event)

      board.reload
      expect(board.data.dig("counts", "d:2026-12-21", "qam")).to eq(1)
      expect(board.data["updatedAt"]).to be > 1_797_871_407_921
      entry = board.data["log"].last
      expect(entry).to include(
        "item"    => "qam",
        "changes" => [{ "item" => "qam", "period" => "d:2026-12-21", "delta" => 1 }],
        "answers" => { "Price" => 92 },
      )
      expect(entry["hooks"]).to contain_exactly(
        hash_including("kind" => "invocation", "invoke" => "remove-item name:Turnips", "state" => "sent"),
        hash_including("kind" => "event", "eventId" => event.id, "state" => "sent"),
      )
    end

    it "counts the early hours toward the day before, as the board does" do
      travel_to(Time.utc(2026, 12, 21, 11, 30))

      board.mark_done!("Turnip Prices AM")

      expect(board.reload.data["counts"].keys).to eq(["d:2026-12-20"])
    end

    it "fills a weekly quest under the Monday of its week" do
      travel_to(Time.utc(2026, 12, 24, 18))

      board.mark_done!("Weekly Shop")

      expect(board.reload.data.dig("counts", "w:2026-12-21", "qweek")).to eq(3)
    end

    it "leaves a quest already done, a quest with no fixed target, and one that isn't there" do
      board.mark_done!("Turnip Prices AM")
      rev = board.reload.rev

      expect(board.mark_done!("Turnip Prices AM")).to be_nil
      expect(board.mark_done!("Every Talk")).to be_nil
      expect(board.mark_done!("Turnip Prices PM")).to be_nil
      expect(board.reload).to have_attributes(rev: rev)
      expect(board.data["log"].length).to eq(1)
    end

    it "tells an open board the entry it logged, so the board's next save keeps it" do
      allow(MonitorChannel).to receive(:broadcast_to)

      entry = board.mark_done!("Turnip Prices AM")
      board.mark_done!("Turnip Prices AM")

      expect(MonitorChannel).to have_received(:broadcast_to).once.with(
        board.user,
        { id: :"quest-board-#{board.id}", entry: entry },
      )
      expect(board.reload.data["log"].last["id"]).to eq(entry[:id])
    end
  end
end
