require "rails_helper"

# Asking people to an event, answering, and what someone who isn't on its
# calendar can and can't reach.
RSpec.describe "Agenda invitations" do
  let(:owner)    { create(:user) }
  let(:lisa)     { create(:user, username: "lisa") }
  let(:stranger) { create(:user, username: "whit", email: "whit@example.com") }
  let(:agenda)   { create(:agenda, user: owner, name: "Private") }
  let(:item) {
    create(
      :agenda_item,
      agenda:   agenda,
      kind:     :event,
      name:     "Surprise",
      notes:    "Bring cake",
      start_at: 2.hours.from_now,
      end_at:   3.hours.from_now,
    )
  }

  before { allow(WebPushNotifications).to receive(:send_to) }

  def bootstrap_items
    get agenda_sync_bootstrap_path
    response.parsed_body["items"]
  end

  it "asks someone they know, or anyone by an exact username or email", :aggregate_failures do
    agenda.agenda_shares.create!(user: lisa, permission: :editor)
    sign_in(owner)

    post "/agenda_items/#{item.id}/invitations", params: { user_ids: [lisa.id, stranger.id] }, as: :json
    expect(item.invitations.reload.map(&:user)).to eq([lisa])

    post "/agenda_items/#{item.id}/invitations", params: { address: "whit@example.com" }, as: :json
    expect(response).to have_http_status(:ok)
    expect(item.invitations.reload.map(&:user)).to contain_exactly(lisa, stranger)

    post "/agenda_items/#{item.id}/invitations", params: { address: "whi" }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "shows the event, and only the name of its calendar, to someone asked who isn't on it", :aggregate_failures do
    item.invite!([lisa], by: owner)
    sign_in(lisa)

    shown = bootstrap_items.find { |row| row["name"] == "Surprise" }
    expect(shown).to include("notes" => "Bring cake", "color" => item.display_color, "self_response" => "needsAction")
    expect(shown.values_at("agenda_id", "agenda_name")).to eq([nil, "Private"])
    expect(shown["editable"]).to be_falsey
    expect(response.parsed_body["agendas"].pluck("name")).not_to include("Private")
  end

  it "lets them answer it but not change or delete it", :aggregate_failures do
    item.invite!([lisa], by: owner)
    sign_in(lisa)

    patch "/agenda_items/#{item.id}", params: { agenda_item: { name: "Mine now" } }, as: :json
    expect(response).to have_http_status(:forbidden)
    delete "/agenda_items/#{item.id}", as: :json
    expect(item.reload.name).to eq("Surprise")

    post "/agenda_items/#{item.id}/respond", params: { response: "accepted" }, as: :json
    expect(response).to have_http_status(:ok)
    expect(item.invitations.first).to be_accepted
  end

  it "marks an event tentative and finalizes it, leaving everything else alone", :aggregate_failures do
    sign_in(owner)

    patch "/agenda_items/#{item.id}", params: { agenda_item: { status: "tentative" } }, as: :json
    expect(item.reload).to have_attributes(status: "tentative", name: "Surprise")
    patch "/agenda_items/#{item.id}", params: { agenda_item: { status: "confirmed" } }, as: :json
    expect(item.reload).to be_confirmed
    patch "/agenda_items/#{item.id}", params: { agenda_item: { status: "cancelled" } }, as: :json
    expect(item.reload).to be_confirmed
  end

  it "keeps each person's own reminders, with their default for the rest", :aggregate_failures do
    item.invite!([lisa], by: owner)
    AgendaPreference.for(owner).update!(default_reminder_minutes: [15])
    sign_in(lisa)
    patch "/agenda_items/#{item.id}/reminder", params: { minutes: [1440, 60] }, as: :json

    expect(response.parsed_body.dig("preferences", "reminders", "items")).to eq({ item.id.to_s => [60, 1440] })
    expect(AgendaReminders.for(lisa, item)).to have_attributes(minutes: [60, 1440], own: true)
    expect(AgendaReminders.for(owner, item)).to have_attributes(minutes: [15], own: false)

    patch "/agenda_items/#{item.id}/reminder", params: { minutes: "default" }, as: :json
    expect(AgendaReminder.count).to eq(0)
  end
end
