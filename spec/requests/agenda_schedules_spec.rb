require "rails_helper"

RSpec.describe "Agenda schedules" do
  let(:user)   { create(:user) }
  let(:agenda) { create(:agenda, user: user) }

  before { sign_in(user) }

  it "makes one series when the same save is sent twice", :aggregate_failures do
    body = {
      agenda_schedule: {
        agenda_id: agenda.id, name: "Swim", kind: :event, start_time: "16:00", duration_minutes: 60,
        starts_on: 1.week.from_now.to_date.iso8601, recurrence: { freq: :weekly, by_day: [:tue] },
        client_mutation_id: "abc-1",
      },
    }
    2.times { post agenda_schedules_path, params: body, as: :json }

    expect(response).to have_http_status(:ok)
    expect(agenda.agenda_schedules.pluck(:name, :id)).to eq([["Swim", response.parsed_body["id"]]])
  end
end
