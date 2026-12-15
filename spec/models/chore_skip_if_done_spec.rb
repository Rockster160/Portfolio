require "rails_helper"

RSpec.describe Chore, "letting a scheduled day go when it was just done" do
  let(:user)    { create(:user) }
  let(:tuesday) { Date.new(2026, 12, 15) }
  let(:chore) {
    create(
      :chore,
      created_by_user: user,
      name:            "Go get mail",
      recurrence:      { freq: "weekly", by_day: ["tue"] },
    )
  }

  around { |example| travel_to(Time.zone.local(2026, 12, 15, 12)) { example.run } }

  def done_on(date)
    create(
      :chore_completion,
      chore:        chore,
      user:         user,
      day_key:      date,
      completed_at: ChoreDay.starts_at(date, user) + 8.hours,
    )
  end

  def row_on(day)
    ChoreSerializer.new(chore.reload, viewer: user, day: day).as_json
  end

  it "comes due on its day anyway without the rule", :aggregate_failures do
    done_on(tuesday - 1)

    expect(chore.matches_day?(tuesday, user)).to be(true)
    expect(row_on(tuesday)[:due_today]).to be(true)
  end

  it "lets the day go when it was done within the window before it", :aggregate_failures do
    chore.update!(skip_if_done_within_days: 1)
    done_on(tuesday - 1)

    expect(chore.matches_day?(tuesday, user)).to be(false)
    expect(row_on(tuesday)).to include(due_today: false, today_visible: false)
    expect(row_on(tuesday + 1)[:today_visible]).to be(false)
    expect(chore.matches_day?(tuesday + 7, user)).to be(true)
  end

  it "keeps a day it was done before the window opened" do
    chore.update!(skip_if_done_within_days: 1)
    done_on(tuesday - 2)

    expect(chore.matches_day?(tuesday, user)).to be(true)
  end

  it "counts a completion on the day itself as that day's own" do
    chore.update!(skip_if_done_within_days: 1)
    done_on(tuesday)

    expect(chore.matches_day?(tuesday, user)).to be(true)
  end

  it "lets the day go on the upcoming calendar too" do
    chore.update!(skip_if_done_within_days: 2)
    done_on(tuesday + 5)

    expect(chore.upcoming_days(from: tuesday, days: 14, user: user)).to eq([tuesday, tuesday + 14])
  end
end
