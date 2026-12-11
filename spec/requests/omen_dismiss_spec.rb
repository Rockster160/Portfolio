require "rails_helper"

# Letting go of a condition that is still standing open.
#
# It is NOT resolving it — nobody checked. What it buys is the KEY: while an
# omen stands open it owns its key, so every later occurrence lands on the same
# buried bubble instead of announcing itself. Without a way out, one omen
# nobody deals with silently eats every one after it.
RSpec.describe "Omen dismissal", type: :request do
  let(:user) { User.me }
  let!(:conversation) { Conversation.create!(user: user, mode: :familiar, familiar_theme: :byte) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def raise_omen(key, body)
    Familiar::Omens.raise!(user: user, key: key, body: body)
  end

  it "lists what is still standing" do
    raise_omen("gate", "The gate is open")

    get omens_path

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["omens"].pluck("body")).to eq(["The gate is open"])
  end

  it "lets go of one and answers with what's left" do
    omen = raise_omen("gate", "The gate is open")
    raise_omen("garage", "Garage is open")

    post omen_dismiss_path(omen.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["omens"].pluck("key")).to eq(["garage"])
    expect(omen.reload).to be_status_dismissed
  end

  it "404s on one that is already closed rather than pretending" do
    omen = raise_omen("gate", "The gate is open")
    Familiar::Omens.resolve!(user: user, key: "gate")

    post omen_dismiss_path(omen.id)

    expect(response).to have_http_status(:not_found)
  end

  it "cannot reach somebody else's" do
    other = create(:user)
    Conversation.create!(user: other, mode: :familiar, familiar_theme: :byte)
    theirs = Familiar::Omens.raise!(user: other, key: "gate", body: "Their gate is open")

    post omen_dismiss_path(theirs.id)

    expect(response).to have_http_status(:not_found)
    expect(theirs.reload).to be_status_open
  end
end
