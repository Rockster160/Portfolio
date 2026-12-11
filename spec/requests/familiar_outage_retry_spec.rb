require "rails_helper"

RSpec.describe "Retrying a message that didn't go through", type: :request do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }

  def sign_in_as(target)
    post login_path, params: { user: { username: target.username, password: "password123" } }
  end

  def message(state:, direction: :outbound)
    convo.messages.create!(user: user, direction: direction, state: state, body: "are you there?")
  end

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(SlackNotifier).to receive(:notify)
    user.update!(password: "password123", password_confirmation: "password123")
    sign_in_as(user)
    Familiar::Outage.clear!
  end

  after { Familiar::Outage.clear! }

  around { |example| Sidekiq::Testing.fake! { example.run } }

  it "sends a failed message of your own back through" do
    msg = message(state: :failed)

    post message_retry_path(msg)

    expect(response).to have_http_status(:ok)
    expect(msg.reload.state).not_to eq("failed")
  end

  it "clears the outage marker so the bubble stops saying undelivered" do
    Familiar::Outage.down!(detail: "no credits")
    msg = message(state: :failed)
    msg.update!(metadata: { "failure" => Familiar::Outage::REASON })

    post message_retry_path(msg)

    # Still down, so it fails again — but under a fresh failure, not the stale one.
    expect(msg.reload.metadata["failure"]).to eq(Familiar::Outage::REASON)
    expect(msg.state).to eq("failed")
  end

  it "refuses a message that didn't fail, and one of Familiar's own" do
    [message(state: :delivered), message(state: :failed, direction: :inbound)].each do |msg|
      post message_retry_path(msg)

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
