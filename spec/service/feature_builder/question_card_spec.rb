require "rails_helper"

RSpec.describe FeatureBuilder::QuestionCard do
  # The merge queue locks its owner's row, so the owner is a user of this
  # example's own rather than the shared User.me row other processes lock too.
  let(:user)   { create(:user, role: :admin) }
  let(:thread) { user.conversations.create!(mode: :familiar, last_message_at: Time.current) }
  let(:build)  {
    allow(FeatureBuildStartWorker).to receive(:perform_async)
    message = FeatureBuilder.start!(user: user, conversation: thread, text: "add dark mode")
    FeatureBuild.find(message.metadata["feature_build_id"])
  }
  let(:choices) {
    [
      "Yes",
      "Yes, and don't ask again for bundle exec rspec commands",
      "No, and tell Claude what to do differently",
    ]
  }

  before {
    allow(User).to receive(:me).and_return(user)
    allow(FeatureBuilderFeedbackWorker).to receive(:perform_in)
  }

  def prompt!(question="Bash command\n\nDo you want to proceed?", with: choices)
    FeatureBuilder.update_from_mini!(build, {
      "waiting_at" => Time.current.iso8601,
      "question"   => question,
      "choices"    => with,
    })
    thread.messages.order(:id).last
  end

  def waiting_ids
    Familiar::Waiting.messages(user).map(&:id)
  end

  def mini(choice: nil)
    body = { "action" => "message", "build_id" => build.id }
    body["choice"] = choice if choice
    stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including(body),
    ).to_return(status: 200, body: "{}")
  end

  it "draws a Claude Code prompt's choices as buttons on its card", :aggregate_failures do
    card = prompt!

    expect(card.body).to include("Do you want to proceed?")
    expect(card.metadata["talent_name"]).to eq(described_class::TALENT_NAME)
    expect(card.metadata["buttons"].pluck("id", "label")).to eq([1, 2, 3].zip(choices))
    expect(waiting_ids).to eq([card.id])
  end

  it "presses the tapped choice's number in the session, and stops waiting", :aggregate_failures do
    card = prompt!
    pressed = mini(choice: 2)
    action = ConversationAction.find_by!(request_id: card.metadata["action_request_id"])
    button = described_class.button_for(action, "2")

    action.apply_decision!(value: button["id"], source: :user)
    described_class.tapped!(action, button, user)

    expect(pressed).to have_been_requested
    expect(card.reload.metadata["buttons_outcome"]).to eq("You pressed \"#{choices[1]}\"")
    expect(build.reload.question).to be_nil
    expect(waiting_ids).to be_empty
  end

  it "takes the buttons away once the question is answered by a reply", :aggregate_failures do
    card = prompt!
    mini

    FeatureBuilder.answer!(build, "run only the model specs")

    expect(card.reload.metadata["action_state"]).to eq("decided")
    expect(waiting_ids).to be_empty
  end

  it "settles an earlier prompt's card when the build stops on another", :aggregate_failures do
    first = prompt!("Edit file\n\nDo you want to proceed?")
    second = prompt!("Bash command\n\nDo you want to proceed?")

    expect(first.reload.metadata["action_state"]).to eq("decided")
    expect(second.reload.metadata["action_state"]).to eq("pending")
    expect(waiting_ids).to eq([second.id])
  end

  it "waits on a question in the session's own words, which has no buttons", :aggregate_failures do
    card = prompt!("1. Dark by default?\n2. Follow the system setting?", with: nil)

    expect(card.metadata).not_to include("talent_name")
    expect(waiting_ids).to eq([card.id])
  end
end
