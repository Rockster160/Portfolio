require "rails_helper"

RSpec.describe "Agenda guests" do
  let(:user)   { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:item)   { create(:agenda_item, agenda: agenda, kind: :event, name: "Game night", end_at: 2.hours.from_now) }
  let!(:carlos) { user.contacts.create!(name: "Carlos", notes: "allergic to peanuts") }

  before { sign_in(user) }

  def guests_in(response)
    response.parsed_body["guests"].map { |guest| guest.slice("name", "status") }
  end

  it "puts a contact on the list as invited and answers with the event" do
    post agenda_item_guests_path(item), params: { contact_id: carlos.id }, as: :json

    expect(response).to have_http_status(:ok)
    expect(guests_in(response)).to eq([{ "name" => "Carlos", "status" => "invited" }])
    expect(JSON.parse(response.parsed_body.dig("presentation_attrs", "guests")).first["name"]).to eq("Carlos")
  end

  it "finds a contact by a typed name" do
    post agenda_item_guests_path(item), params: { name: "carlos", status: "confirmed" }, as: :json

    expect(guests_in(response)).to eq([{ "name" => "Carlos", "status" => "confirmed" }])
  end

  it "changes a guest's status and takes them off" do
    guest = item.guests.create!(contact: carlos)

    patch agenda_item_guest_path(item, guest), params: { status: "tentative" }, as: :json
    expect(guests_in(response)).to eq([{ "name" => "Carlos", "status" => "tentative" }])

    delete agenda_item_guest_path(item, guest), as: :json
    expect(guests_in(response)).to eq([])
    expect(AgendaGuest.count).to eq(0)
  end

  it "writes down an occurrence of a repeat to put someone on it" do
    schedule = create(:agenda_schedule, agenda: agenda, kind: :event, name: "Poker", duration_minutes: 60)
    phantom = "p-#{schedule.id}-#{(Date.current + 5.days).iso8601}"

    expect {
      post agenda_item_guests_path(phantom), params: { contact_id: carlos.id }, as: :json
    }.to change(AgendaItem, :count).by(1)

    expect(AgendaItem.last.guests.map(&:contact)).to eq([carlos])
  end

  it "never puts someone else's contact on the list" do
    stranger = create(:user).contacts.create!(name: "Priya")

    post agenda_item_guests_path(item), params: { contact_id: stranger.id }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(AgendaGuest.count).to eq(0)
  end

  it "puts someone on the list by name alone, once" do
    2.times { post agenda_item_guests_path(item), params: { name: " Sam  Smith " }, as: :json }

    expect(guests_in(response)).to eq([{ "name" => "Sam Smith", "status" => "invited" }])
    expect(item.guests.sole.contact).to be_nil
    expect(user.contacts.pluck(:name)).to eq(["Carlos"])
  end

  it "doesn't take a first name for the contact who shares it" do
    user.contacts.create!(name: "Sam", last_name: "Jones")

    post agenda_item_guests_path(item), params: { name: "Sam" }, as: :json

    expect(item.guests.sole.contact).to be_nil
  end

  it "needs a name or a contact" do
    post agenda_item_guests_path(item), params: { name: " " }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "saves a typed name as a contact, keeping where they stand" do
    guest = item.guests.create!(name: "Sam Smith", status: :confirmed)

    post contact_agenda_item_guest_path(item, guest), as: :json

    contact = user.contacts.find_by(name: "Sam", last_name: "Smith")
    expect(response.parsed_body["guests"].sole).to include(
      "name" => "Sam Smith", "status" => "confirmed", "contact_id" => contact.id
    )
  end

  it "uses the contact already saved under that name" do
    guest = item.guests.create!(name: "carlos")

    expect { post contact_agenda_item_guest_path(item, guest), as: :json }.not_to change(Contact, :count)
    expect(item.guests.sole.contact).to eq(carlos)
  end

  it "refuses a status it doesn't know" do
    post agenda_item_guests_path(item), params: { contact_id: carlos.id, status: "maybe" }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(AgendaGuest.count).to eq(0)
  end

  it "leaves an event on a calendar they can't edit alone" do
    other = create(:agenda_item, agenda: create(:agenda), kind: :event, end_at: 1.hour.from_now)

    post agenda_item_guests_path(other), params: { contact_id: carlos.id }, as: :json

    expect(response).to have_http_status(:not_found)
    expect(AgendaGuest.count).to eq(0)
  end

  it "lists their contacts' names for the picker" do
    user.contacts.create!(name: "Ana", last_name: "Ruiz")
    create(:user).contacts.create!(name: "Zed")

    get names_contacts_path, as: :json

    expect(response.parsed_body.pluck("name")).to eq(["Ana Ruiz", "Carlos"])
  end
end
