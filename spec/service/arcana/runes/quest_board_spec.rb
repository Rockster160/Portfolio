require "rails_helper"

RSpec.describe Arcana::Runes::QuestBoard do
  let(:user) { create(:user) }
  let(:board) {
    user.quest_boards.create!(name: "Animal Crossing", data: {
      settings: { resetHour: 6 },
      items:    [{
        id:     "qam",
        name:   "Turnip Prices AM",
        reset:  :daily,
        target: { mode: :fixed, value: 1 },
        hooks:  [{ on: :complete, kind: :event, name: "Turnip Price" }],
      }],
    }.deep_stringify_keys)
  }
  let(:event) {
    user.action_events.create!(name: "Turnip Price", notes: "AM 92", data: { values: { Price: 92 } })
  }

  describe "#mark_done" do
    it "ticks the named quest on the named board, once" do
      board
      code = <<~ARCANA
        logged = ActionEvent.find(#{event.id})::ActionEvent
        marked = QuestBoard.mark_done("animal crossing", "Turnip Prices AM", logged)::Boolean
        again = QuestBoard.mark_done("Animal Crossing", "Turnip Prices AM", logged)::Boolean
        nowhere = QuestBoard.mark_done("Gym", "Turnip Prices AM")::Boolean
      ARCANA
      Arcana::Validator.validate!(code)

      casting = Arcana::Casting.call(user, code, {})

      expect(casting.ctx[:vars].transform_values { |var| var[:value] }).to include(
        marked:  true,
        again:   false,
        nowhere: false,
      )
      expect(board.reload.data["log"].last["hooks"].pluck("eventId")).to eq([event.id])
    end
  end
end
