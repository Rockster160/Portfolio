require "rails_helper"

RSpec.describe "Familiar calendar_signup_link talent" do
  let(:user) { create(:user) }
  let(:chat) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:talent) { Familiar::Talents[:calendar_signup_link] }
  let!(:agenda) { create(:agenda, user: user, name: "Painter Family") }

  def run(payload)
    normalized, errors = Familiar::Talents.validate_payload(talent, payload)
    raise errors.join(", ") if errors.any?

    ctx = Familiar::TalentContext.new(user, conversation: chat)
    resolved = normalized.merge(talent[:confirm].call(normalized, ctx)[:resolved])
    Interaction.start(user, source: :familiar) {
      talent[:execute].call(resolved, Familiar::TalentContext.new(user, conversation: chat))
    }
  end

  it "makes the link once and gives the same one after", :aggregate_failures do
    first = run({ calendar: "painter" })

    token = agenda.reload.join_token
    expect(first[:link]).to eq("http://localhost:3141/calendar/link/#{token}")
    expect(run({ calendar: "Painter Family" })[:link]).to eq(first[:link])
  end

  it "swaps it for a new one, and turns it off", :aggregate_failures do
    old = agenda.join_link!

    expect(run({ calendar: "painter", change: "New" })[:link]).not_to include(old)
    expect(agenda.reload.join_token).not_to eq(old)

    expect(run({ calendar: "painter", change: "off" })[:link]).to be_nil
    expect(agenda.reload.join_token).to be_nil
  end

  it "puts the old link back on a dispel" do
    old = agenda.join_link!
    run({ calendar: "painter", change: "off" })

    Dispel.call(user)

    expect(agenda.reload.join_token).to eq(old)
  end

  it "refuses the link to a calendar someone else runs" do
    other = create(:agenda, name: "Lopez")
    other.agenda_shares.create!(user: user, permission: :editor)

    expect { run({ calendar: "Lopez" }) }.to raise_error(/only whoever owns Lopez/)
    expect(other.reload.join_token).to be_nil
  end
end
