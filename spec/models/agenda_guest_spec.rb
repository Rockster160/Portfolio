require "rails_helper"

RSpec.describe AgendaGuest do
  let(:user)   { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:item)   { create(:agenda_item, agenda: agenda, kind: :event, name: "Game night", end_at: 2.hours.from_now) }
  let(:carlos) { user.contacts.create!(name: "Carlos") }
  let(:dana)   { user.contacts.create!(name: "Dana", last_name: "Reyes") }
  let(:whit)   { user.contacts.create!(name: "Whit") }

  it "lists who's coming first, then maybes, no answer yet, and no" do
    item.set_guests!([whit], status: :declined)
    item.set_guests!([dana], status: :invited)
    item.set_guests!([carlos], status: :confirmed)

    expect(item.guest_list.map { |guest| guest.values_at(:name, :status) }).to eq(
      [["Carlos", "confirmed"], ["Dana Reyes", "invited"], ["Whit", "declined"]],
    )
  end

  it "moves someone already on the list rather than adding them twice" do
    item.set_guests!([carlos], status: :invited)
    item.set_guests!([carlos], status: :confirmed)

    expect(item.guests.map(&:status)).to eq(["confirmed"])
  end

  it "keeps the name on the list when the contact is deleted" do
    item.set_guests!([dana], status: :confirmed)
    dana.destroy!

    expect(item.reload.guest_list.map { |guest| guest.values_at(:name, :status, :contact_id) }).to eq(
      [["Dana Reyes", "confirmed", nil]],
    )
  end

  it "takes people off the list" do
    item.set_guests!([carlos, dana], status: :invited)
    item.remove_guests!([carlos])

    expect(item.guest_list.pluck(:name)).to eq(["Dana Reyes"])
  end

  it "brings the event to an open calendar page without saving it" do
    item.update_columns(updated_at: 1.day.ago) # rubocop:disable Rails/SkipsModelValidations
    expect_any_instance_of(Agenda).to receive(:broadcast!)
    expect_any_instance_of(AgendaItem).not_to receive(:invoke_arcana)
    expect(GoogleCalendar::ItemMirror).not_to receive(:patch!)

    item.set_guests!([carlos], status: :invited)

    expect(item.reload.updated_at).to be > 1.minute.ago
  end

  it "has no guests on an occurrence that hasn't been written down" do
    schedule = create(:agenda_schedule, agenda: agenda, kind: :event, duration_minutes: 60)
    phantom = AgendaItem.locate("p-#{schedule.id}-#{(Date.current + 5.days).iso8601}", agenda: agenda)

    expect(phantom.guest_list).to eq([])
    expect(phantom.serialize[:guests]).to eq([])
  end
end
