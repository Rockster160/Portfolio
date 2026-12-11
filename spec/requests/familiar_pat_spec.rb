require "rails_helper"

# Tapping the pet: a fun face for a moment, a slightly lighter mood, and a
# hearth's dream put away until the next one.
RSpec.describe "Tapping the pet", type: :request do
  let(:user) { User.me }
  let!(:hearth) {
    user.conversations.create!(
      mode: :familiar, name: "Home", last_message_at: Time.current, familiar_expression: "neutral",
      metadata: { "hearth" => true },
    )
  }

  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    host! "familiar.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def pat!(convo=hearth)
    post "/familiar/pat", params: { conversation_id: convo.id }, as: :json
    response.body.present? ? response.parsed_body : nil
  end

  before {
    sign_in
    allow(MonitorChannel).to receive(:broadcast_to)
  }

  it "flashes one of the pet's fun faces and tells every screen" do
    body = pat!

    expect(response).to have_http_status(:ok)
    expect(Familiar::Faces::TAPPED.map(&:to_s)).to include(body["flash"])
    expect(Familiar::Faces.selectable(hearth.familiar_theme).map(&:to_s)).to include(body["flash"])
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      user, hash_including(data: hash_including(kind: :familiar_pat, conversation_id: hearth.id, flash: body["flash"])),
    )
  end

  it "puts the hearth's dream away from the moment it's tapped" do
    freeze_time {
      body = pat!

      expect(hearth.reload.dream_dismissed_at).to eq(Time.current.floor(3))
      expect(Time.zone.parse(body["dream_dismissed_at"])).to eq(Time.current.floor(3))
    }
  end

  it "lightens the mood a little each tap, never into a scowl or affection" do
    faces = Array.new(8) { pat!["expression"] }

    expect(faces.first).to eq("neutral")
    expect(faces.last).not_to eq("neutral")
    expect(faces.map(&:to_sym) & (Familiar::Faces::IRRITATED + Familiar::Faces::TENDER)).to be_empty
    expect(hearth.reload.familiar_expression).to eq(faces.last)
  end

  it "starts over from a face something else gave it" do
    4.times { pat! }
    hearth.update!(familiar_expression: "sad")

    expect(pat!["expression"]).to eq("sad")
  end

  it "leaves a sleeping pet asleep, with no face flashed over it" do
    hearth.update!(familiar_expression: "sleeping")
    body = pat!

    expect(body["expression"]).to eq("sleeping")
    expect(body["flash"]).to be_nil
  end

  it "leaves somebody else's pet alone" do
    other = create(:user).conversations.create!(mode: :familiar, name: "Theirs", last_message_at: Time.current)
    pat!(other)

    expect(response).to have_http_status(:not_found)
  end
end
