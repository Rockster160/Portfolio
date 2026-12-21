require "rails_helper"

RSpec.describe AgendaTestflightWorker do
  let(:agenda) { create(:agenda, name: "Lopez") }
  let(:lisa) { create(:user, username: nil, email: "lisa.m@example.com", invitation_token: "abc-def") }
  let(:share) { agenda.agenda_shares.create!(user: lisa, permission: :editor) }

  it "asks the laptop to add them, named from their email and the calendar" do
    allow(MacAgent).to receive(:testflight).and_return({ ok: true, state: "team_invited" })

    described_class.new.perform(share.id)

    expect(MacAgent).to have_received(:testflight).with(
      app:        :agenda,
      action:     :invite,
      email:      "lisa.m@example.com",
      first_name: "Lisa",
      last_name:  "Lopez",
    )
    expect(share.reload.testflight_state).to eq("team_invited")
  end

  it "keeps the reason when the laptop can't do it" do
    allow(MacAgent).to receive(:testflight).and_return({ ok: false, error: "couldn't reach the laptop" })

    described_class.new.perform(share.id)

    expect(share.reload).to have_attributes(
      testflight_state: "failed",
      testflight_note:  "couldn't reach the laptop",
    )
  end

  it "marks everyone the laptop says is testing now" do
    share.update!(testflight_state: :team_invited)
    allow(MacAgent).to receive(:testflight).and_return({ ok: true, testing: ["Lisa.M@example.com"] })

    described_class.new.perform

    expect(share.reload.testflight_state).to eq("testing")
  end
end
