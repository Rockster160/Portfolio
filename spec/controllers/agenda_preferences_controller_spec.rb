require "rails_helper"

RSpec.describe AgendaPreferencesController, type: :controller do
  let(:user) { create(:user) }
  let!(:my_agenda) { create(:agenda, user: user) }

  before { sign_in user }

  def save_preferences(**attrs)
    patch :update, params: { agenda_preference: attrs }, as: :json
  end

  it "answers the defaults for a user with no row yet" do
    get :show, format: :json

    expect(response).to be_successful
    body = JSON.parse(response.body)
    expect(body["hidden_agenda_ids"]).to eq([])
    expect(body["hide_completed"]).to eq("task" => false, "event" => false, "invocation" => false)
    expect(body["hide_tentative"]).to be(false)
  end

  it "saves the filters and broadcasts them to the user's other clients" do
    expect(MonitorChannel).to receive(:broadcast_to).with(user, hash_including(channel: :agenda))

    save_preferences(
      hidden_agenda_ids:    [my_agenda.id],
      hide_completed:       { task: true, event: false, invocation: false },
      hide_tentative:       true,
      hidden_name_patterns: ["^Focus$", "daily standup"],
    )

    expect(response).to be_successful
    pref = AgendaPreference.for(user)
    expect(pref.hidden_agenda_ids).to eq([my_agenda.id])
    expect(pref.hide_completed["task"]).to be(true)
    expect(pref.hide_tentative).to be(true)
    expect(pref.hidden_name_patterns).to eq(["^Focus$", "daily standup"])
  end

  it "drops inaccessible agenda and schedule ids from what it saves" do
    foreign_agenda = create(:agenda, user: create(:user))
    mine = create(:agenda_schedule, agenda: my_agenda)
    foreign = create(:agenda_schedule, agenda: foreign_agenda)

    save_preferences(
      hidden_agenda_ids:   [my_agenda.id, foreign_agenda.id, 999_999],
      hidden_schedule_ids: [mine.id, foreign.id, 999_999],
    )

    expect(response).to be_successful
    pref = AgendaPreference.find_by(user: user)
    expect(pref.hidden_agenda_ids).to eq([my_agenda.id])
    expect(pref.hidden_schedule_ids).to eq([mine.id])
  end

  it "rejects invalid regex patterns with a 422" do
    save_preferences(hidden_name_patterns: ["[unclosed"])

    expect(response).to have_http_status(:unprocessable_entity)
    expect(AgendaPreference.find_by(user: user)&.hidden_name_patterns).to be_blank
  end

  it "echoes the full snapshot including hidden_schedule_names" do
    schedule = create(:agenda_schedule, agenda: my_agenda, name: "Standup")

    save_preferences(hidden_schedule_ids: [schedule.id])

    body = JSON.parse(response.body)
    expect(body["hidden_schedule_ids"]).to eq([schedule.id])
    expect(body["hidden_schedule_names"]).to eq(schedule.id.to_s => "Standup")
  end
end
