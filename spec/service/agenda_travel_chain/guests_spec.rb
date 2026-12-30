require "rails_helper"

# Someone asked to an event on a calendar they aren't on is given their own drive to it.
RSpec.describe AgendaTravelChain::Guests do
  let(:owner) { create(:user) }
  let(:guest) { create(:user) }
  let(:start) { Time.current.in_time_zone(owner.timezone).noon + 2.days }
  let(:item) {
    create(
      :agenda_item,
      agenda:               create(:agenda, user: owner, name: "Outings"),
      kind:                 :event,
      name:                 "Game",
      location:             "Arena",
      start_at:             start,
      end_at:               start + 2.hours,
      arrive_early_minutes: 5,
    )
  }
  let(:drives) { { "Owner St" => 2400, "Guest St" => 900 } }
  let(:homes) { { owner.id => "Owner St", guest.id => "Guest St" } }

  before do
    allow(WebPushNotifications).to receive(:send_to)
    # Jobs run inline here, where the lock that joins up runs for the same day is never let go.
    allow(AgendaTravelChainSyncWorker).to receive(:perform_async) { |*args|
      AgendaTravelChainSyncWorker.new.perform(*args)
    }
    allow_any_instance_of(User).to receive(:address_book) { |user| book_for(user) }
  end

  def book_for(user)
    home = homes[user.id] && instance_double(Address, street: homes[user.id], loc: [40.5, -111.9])
    book = instance_double(AddressBook)
    allow(book).to receive_messages(
      home: home, current_loc: [40.0, -111.0], plausible_drive?: true, match_contact: nil,
      address_in_phrase: nil, geocode: [40.1, -111.0]
    )
    allow(book).to receive(:traveltime_seconds) { |to, from, **| drives[from] || drives[to] }
    book
  end

  def shown_to(user)
    item.reload.serialize(viewer: user)
  end

  it "shows a guest their own drive and the calendar's name, and the owner theirs", :aggregate_failures do
    item.invite!([guest], by: owner)

    theirs = shown_to(guest)
    expect(theirs).to include(agenda_name: "Outings", agenda_id: nil, metadata: {})
    expect(theirs[:presentation_attrs]).to include(
      "agenda-name"          => "Outings",
      "arrive-early-minutes" => 5,
      "travel-minutes"       => 15,
      "leave-at-epoch"       => (start - 20.minutes).to_i,
      "post-travel-minutes"  => 15,
      "post-arrive-at-epoch" => (start + 2.hours + 15.minutes).to_i,
    )
    expect(theirs.to_json).not_to match(/Owner St|2400/)

    owners = shown_to(owner)
    expect(owners[:presentation_attrs]).to include("travel-minutes" => 40)
    expect(owners.to_json).not_to include("guest_travel")
    expect(item.leave_at(guest)).to eq(start - 20.minutes)
    expect(item.leave_at(owner)).to eq(start - 45.minutes)
  end

  it "follows the event when it moves, and goes with the invitation", :aggregate_failures do
    item.invite!([guest], by: owner)
    item.reload.update!(start_at: start + 1.hour, end_at: start + 3.hours)
    expect(item.reload.leave_at(guest)).to eq(start + 40.minutes)

    item.update!(location: "")
    expect(item.reload.metadata).not_to have_key("guest_travel")

    item.update!(location: "Arena")
    item.uninvite!([guest])
    expect(item.reload.metadata).not_to have_key("guest_travel")
  end

  it "leaves out the drive of a guest with no home saved, rather than showing the owner's" do
    homes.delete(guest.id)
    item.invite!([guest], by: owner)

    expect(shown_to(guest)[:presentation_attrs]).to include("travel-minutes" => 0, "leave-at-epoch" => nil)
  end
end
