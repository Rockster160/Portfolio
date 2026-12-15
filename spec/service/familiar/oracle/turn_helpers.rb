# Shared by the Familiar::Oracle::Turn specs. A turn runs end to end against
# FakeFamiliarClient, which plays one scripted round per entry and keeps every
# request it was sent on `calls`.
RSpec.shared_context "a Familiar turn" do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    convo.update_columns(familiar_theme: "byte", familiar_expression: "happy")
  end

  # The system prompt and the talent schemas only ever reach the model, and the
  # fake client reads neither. Building them is a third of a turn's cost, so it
  # is skipped unless an example is about the request itself (`:request`).
  before { |example|
    next if example.metadata[:request]

    allow(Familiar::Personality).to receive(:for).and_return("")
    allow(Familiar::TalentIndex).to receive(:schemas).and_return([])
  }

  def user_says(text)
    convo.messages.create!(user: user, direction: :outbound, state: :sent, body: text)
  end

  # A hidden message Familiar sent itself: a check-in, a lookout, a job mail,
  # the morning briefing.
  def seed_says(body, **metadata)
    convo.messages.create!(
      user:      user,
      direction: :outbound,
      state:     :sent,
      body:      body,
      metadata:  {
        "kind"   => "familiar_invocation",
        "hidden" => true,
        **metadata.stringify_keys,
      }.compact,
    )
  end

  def run(rounds, text: "hi")
    answer(user_says(text), rounds)
  end

  def answer(message, rounds)
    client = FakeFamiliarClient.new(rounds)
    described_class.run!(message, client: client)
    client
  end

  def reply
    convo.messages.where(direction: :inbound).order(:created_at).last
  end

  # The notes the turn wrote to the model on its last request.
  def nudges(client)
    client.calls.last.input.select { |item| item[:role] == :developer }.pluck(:content).join("\n")
  end
end
