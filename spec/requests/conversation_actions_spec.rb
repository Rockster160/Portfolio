require "rails_helper"

# The cards under a Familiar message: pressing a button, picking one of several,
# approving a feature request, refreshing a form and putting a card away. Each
# kind of card settles once, and only on a value it really offered.
RSpec.describe "Conversation action cards", type: :request do
  let(:user) { User.me }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    user.update!(password: "password123", password_confirmation: "password123")
  end

  def respond!(request_id, value)
    post conversation_action_respond_path(request_id: request_id), params: { value: value }
  end

  # A button under a Familiar message invokes the button's scope.
  describe "message buttons" do
    let(:action) {
      ConversationAction.find_by(user: user, talent_name: Familiar::MessageButtons::TALENT_NAME)
    }

    before do
      allow(Arcana).to receive(:invoke).and_call_original
      user.conversations.create!(mode: :familiar, name: "Familiar")
      Familiar::MessageButtons.send!(
        owner: user, users: [user], key: "door-open", text: "The door is open!",
        buttons: [{ label: "Close the door", invoke: "door", data: { "direction" => "close" } }]
      )
      sign_in(user)
    end

    it "invokes once and settles the message, answering a second press with a conflict", :aggregate_failures do
      respond!(action.request_id, 1)

      expect(response).to have_http_status(:ok)
      expect(Arcana).to have_received(:invoke).with(
        user, "door", hash_including("direction" => "close"), auth: :invoke
      )
      expect(action.reload).to be_decided
      expect(action.message.reload.metadata["buttons_outcome"]).to be_present

      respond!(action.request_id, 1)

      expect(response).to have_http_status(:conflict)
      expect(Arcana).to have_received(:invoke).with(user, "door", anything, auth: :invoke).once
    end

    it "refuses a button the message never offered" do
      respond!(action.request_id, 7)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(action.reload).to be_pending
      expect(Arcana).not_to have_received(:invoke).with(user, "door", anything, anything)
    end
  end

  # Tapping "which one did you mean". The card is the answer, so the tap runs the
  # original call there and then — no model turn behind it, because the answer was
  # decided the moment they pressed it and spending a round trip on having the
  # model re-say it costs money and invites a different answer.
  describe "a pick-one card" do
    let(:action) {
      ConversationAction.where(user: user, talent_name: Familiar::Disambiguation::TALENT_NAME).last
    }

    before do
      household = user.chore_household || ChoreHousehold.create!(name: "Home", owner_user: user)
      ["Light Load Dishes", "Medium~Normal Load Dishes", "Unload Dishwasher"].each { |name|
        create(:chore, created_by_user: user, chore_household: household, name: name)
      }
      Familiar::Oracle::Turn.resolve_call(
        Familiar::Talents[:complete_chore],
        { name: :complete_chore, arguments: { "chore" => "load dishwasher" } },
        user: user, conversation: Conversation.create!(user: user, familiar_theme: :byte),
      )
      sign_in(user)
    end

    # `apply_decision!` takes the action out of `pending` on the first tap, which
    # is what stops a double tap logging the chore twice.
    it "runs the chore they chose, marks the card decided, and ignores a second tap", :aggregate_failures do
      expect { respond!(action.request_id, "Light Load Dishes") }.to change(ChoreCompletion, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(ChoreCompletion.last.chore.name).to eq("Light Load Dishes")
      expect(action.reload).to be_decided
      expect(action.decision["value"]).to eq("Light Load Dishes")

      expect { respond!(action.request_id, "Unload Dishwasher") }.not_to(change(ChoreCompletion, :count))
      expect(response).to have_http_status(:conflict)
    end

    # By value, never by index: a stale card must not run whatever now sits in
    # that position.
    it "refuses a value the card never offered" do
      expect { respond!(action.request_id, "Take Out The Bins") }.not_to(change(ChoreCompletion, :count))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(action.reload).to be_pending
    end
  end

  # Approve under a feature request's card plans it, and the card says so.
  describe "a feature request card" do
    let(:request_row) {
      FeatureRequest.create!(user: user, title: "Repeating timers", body: "Every 30 minutes.")
    }
    let(:card) { Message.find_by("messages.metadata->>'feature_request_id' = ?", request_row.id.to_s) }

    before do
      user.conversations.create!(mode: :familiar, name: "Byte")
      Familiar::FeatureRequests.notify_owner!(request_row)
      sign_in(user)
    end

    it "plans the request and keeps the link to it under the card", :aggregate_failures do
      respond!(card.metadata["action_request_id"], 1)

      expect(response).to have_http_status(:ok)
      expect(request_row.reload).to be_status_planned
      expect(card.reload.metadata).to include(
        "action_state"    => "decided",
        "buttons_outcome" => "Approved ✓",
      )
      expect(card.metadata["buttons"].pluck("label")).to include("Open feature")
    end

    it "doesn't take the link as a press" do
      respond!(card.metadata["action_request_id"], 2)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(request_row.reload).to be_status_open
    end
  end

  # A choice under a Claude Code prompt a build stopped on is pressed on the Mini.
  describe "a build's prompt card" do
    let(:thread) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }
    let(:build) {
      allow(FeatureBuildStartWorker).to receive(:perform_async)
      message = FeatureBuilder.start!(user: user, conversation: thread, text: "add dark mode")
      FeatureBuild.find(message.metadata["feature_build_id"])
    }
    let(:card) { thread.messages.order(:id).last }

    before do
      FeatureBuilder.update_from_mini!(build, {
        "waiting_at" => Time.current.iso8601,
        "question"   => "Bash command\n\nDo you want to proceed?",
        "choices"    => ["Yes", "No, and tell Claude what to do differently"],
      })
      sign_in(user)
    end

    it "sends the choice's number to the Mini and settles the card", :aggregate_failures do
      pressed = stub_request(:post, %r{/familiar/builder\z}).with(
        body: hash_including("build_id" => build.id, "choice" => 2),
      ).to_return(status: 200, body: "{}")

      respond!(card.metadata["action_request_id"], 2)

      expect(response).to have_http_status(:ok)
      expect(pressed).to have_been_requested
      expect(card.reload.metadata).to include("action_state" => "decided")
      expect(build.reload.question).to be_nil
    end
  end

  describe "the card itself" do
    let(:conversation) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }

    before { sign_in(user) }

    def card(kind: :question, talent_name: "familiar_pick")
      ConversationAction.create_request!(
        user: user, conversation: conversation, kind: kind, talent_name: talent_name,
        buttons: [{ "id" => 1, "label" => "Puppy Fed", "value" => "Puppy Fed" }],
        timeout_seconds: 1.hour
      )
    end

    # A summons form asking to be rebuilt as it's shown. The answer goes out as an
    # ordinary message update; the response only says it happened.
    describe "refreshing a form" do
      let(:summons) {
        user.summonses.create!(
          question: "Shopping at Costco",
          options:  [{ type: :text, question: "Spent", default: "" }],
        )
      }

      before { allow(MonitorChannel).to receive(:broadcast_to) }

      def refresh!(action)
        post conversation_action_refresh_path(request_id: action.request_id)
      end

      it "rebuilds a pending summons form, and refuses once it has been answered" do
        conversation
        action = Familiar::SummonsDelivery.post!(user, summons)
        summons.update!(question: "Shopping at Harmon's")

        refresh!(action)

        expect(response).to have_http_status(:ok)
        expect(action.message.reload.body).to eq("Shopping at Harmon's")

        summons.update!(response: { "Spent" => "12" })
        refresh!(action)

        expect(response).to have_http_status(:conflict)
      end

      it "is only for forms" do
        refresh!(card)

        expect(response).to have_http_status(:not_found)
      end
    end

    # The × on an action card: put away without an answer. Nothing runs, and the
    # card stops holding the bottom of the thread.
    describe "dismissing" do
      def dismiss!(action)
        post conversation_action_dismiss_path(request_id: action.request_id)
      end

      it "settles the card without running anything, and it can't then be answered", :aggregate_failures do
        action = card
        expect(Familiar::Disambiguation).not_to receive(:chose!)

        dismiss!(action)

        expect(response).to have_http_status(:ok)
        expect(action.reload).to be_aborted
        expect(action.message.reload.metadata["action_state"]).to eq("dismissed")

        respond!(action.request_id, "Puppy Fed")
        expect(response).to have_http_status(:conflict)
      end

      it "leaves an answered card alone" do
        action = card
        action.apply_decision!(value: "Puppy Fed")

        dismiss!(action)

        expect(response).to have_http_status(:conflict)
        expect(action.reload).to be_decided
      end

      # A Claude Code hook sits blocked on these; they have their own Deny.
      it "won't put away a permission a hook is waiting on" do
        action = card(kind: :permission, talent_name: "Bash")

        dismiss!(action)

        expect(response).to have_http_status(:conflict)
        expect(action.reload).to be_pending
      end
    end
  end
end
