require "rails_helper"

RSpec.describe AgendaItemUrl do
  it "opens an all-day event on its own day for someone in another zone" do
    owner = create(:user)
    west = create(:user)
    allow(west).to receive(:timezone).and_return("America/Los_Angeles")
    start = ActiveSupport::TimeZone[owner.timezone].local(2027, 1, 6)
    item = create(
      :agenda_item, agenda: create(:agenda, user: owner), kind: :event, all_day: true,
      start_at: start, end_at: start + 1.day
    )

    expect(described_class.for(item, west)).to include("date=2027-01-06")
  end
end
