require "rails_helper"

RSpec.describe Chore, "priority bumps and escalation" do
  let(:user)  { create(:user) }
  let(:chore) { create(:chore, created_by_user: user, name: "Trim Fae Nails", priority: :normal) }

  it "ranks at the bump until it's next done, and again if that's taken back", :aggregate_failures do
    chore.bump_priority!(:high)
    expect(chore.effective_priority).to eq("high")
    expect(chore.priority).to eq("normal")

    completion = ChoreCompleter.new(chore, user).call.completion
    expect(chore.reload.effective_priority).to eq("normal")

    completion.destroy!
    expect(chore.reload.effective_priority).to eq("high")
  end

  it "never ranks a chore below its own priority" do
    chore.update!(priority: :critical)
    chore.bump_priority!(:high)

    expect(chore.effective_priority).to eq("critical")
  end

  it "takes a bump off with none, and refuses a level that isn't one", :aggregate_failures do
    chore.bump_priority!(:high)
    chore.bump_priority!("none")

    expect(chore.reload.priority_bump).to be_nil
    expect(chore.effective_priority).to eq("normal")
    expect { chore.bump_priority!("asap") }.to raise_error(ArgumentError)
  end

  describe "escalating after a wait" do
    let(:tuesday) { Date.new(2026, 12, 15) }

    before {
      chore.update!(
        recurrence:          { freq: "weekly", by_day: ["tue"] },
        escalate_after_days: 7,
        escalate_to:         :high,
      )
      create(
        :chore_completion,
        chore:        chore,
        user:         user,
        day_key:      tuesday - 14,
        completed_at: ChoreDay.starts_at(tuesday - 14, user) + 8.hours,
      )
    }

    def row_on(day)
      travel_to(ChoreDay.starts_at(day, user) + 6.hours) {
        ChoreSerializer.new(chore.reload, viewer: user, day: day).as_json
      }
    end

    # Missed on the 8th, so on the 15th it has waited seven days, counted
    # from the first day it was missed rather than the latest.
    it "rises once it has waited the set days, keeping its own priority for the form", :aggregate_failures do
      expect(row_on(tuesday - 1)).to include(priority: "normal", priority_rank: 2)

      row = row_on(tuesday)
      expect(row).to include(priority: "high", priority_rank: 3, base_priority: "normal")
    end

    it "drops back the moment it's done" do
      travel_to(ChoreDay.starts_at(tuesday, user) + 6.hours) { ChoreCompleter.new(chore, user).call }

      expect(row_on(tuesday)[:priority]).to eq("normal")
    end
  end
end
