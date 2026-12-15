require "rails_helper"

RSpec.describe FamiliarController, type: :controller do
  let(:user)  { User.me }
  let(:convo) { user.conversations.create!(name: "t", mode: :claude) }

  before do
    allow(MacAgent).to receive(:notify_action_decision).and_return(nil)
    sign_in user
  end

  describe "POST #respond_action" do
    it "records a single-value decision and updates the message" do
      action = ConversationAction.create_request!(
        user: user, conversation: convo, kind: :permission,
        title: "Bash", buttons: [{ label: "Allow", value: "allow" }, { label: "Deny", value: "deny" }],
      )

      post :respond_action, params: { request_id: action.request_id, value: "allow" }

      expect(response).to be_successful
      body = JSON.parse(response.body)
      expect(body["state"]).to eq("decided")
      expect(body["decision"]["value"]).to eq("allow")
      expect(action.reload.decided?).to eq(true)
    end

    it "records a multi-value decision as an array" do
      action = ConversationAction.create_request!(
        user: user, conversation: convo, kind: :question,
        buttons: [{ label: "A", value: "a" }, { label: "B", value: "b" }],
        multi_select: true,
      )

      post :respond_action, params: { request_id: action.request_id, value: ["a", "b"] }

      expect(response).to be_successful
      expect(action.reload.decision["value"]).to eq(["a", "b"])
    end

    it "returns 409 if the action was already decided" do
      action = ConversationAction.create_request!(
        user: user, conversation: convo, kind: :permission,
        buttons: [{ label: "Ok", value: "ok" }],
      )
      action.apply_decision!(value: "ok")

      post :respond_action, params: { request_id: action.request_id, value: "ok" }

      expect(response).to have_http_status(:conflict)
    end

    it "returns 404 if the request_id is unknown" do
      post :respond_action, params: { request_id: "no-such-id", value: "x" }
      expect(response).to have_http_status(:not_found)
    end

    it "for Incantation-kind actions, dispatches a follow-up Incantation command" do
      speak_convo = user.conversations.create!(name: "j", mode: :speak)
      action = ConversationAction.create_request!(
        user: user, conversation: speak_convo, kind: :speak,
        buttons: [{ label: "Kitchen", value: "kitchen" }],
      )

      expect(SpeakWorker).to receive(:perform_async).with(kind_of(Integer))

      post :respond_action, params: { request_id: action.request_id, value: "kitchen" }
      expect(response).to be_successful
      # The synthesised outbound message with body="kitchen" should be there.
      expect(speak_convo.messages.outbound.last.body).to eq("kitchen")
    end

    context "with a familiar_proposals action (incremental checkbox taps)" do
      let(:familiar_convo) { user.conversations.create!(name: "b", mode: :familiar) }

      def proposal_action
        ConversationAction.create_request!(
          user: user, conversation: familiar_convo, kind: :custom,
          talent_name: "familiar_proposals", multi_select: true,
          buttons: [
            { "id" => 1, "label" => "A", "talent_name" => "spec_x", "payload" => {}, "status" => "pending" },
            { "id" => 2, "label" => "B", "talent_name" => "spec_x", "payload" => {}, "status" => "pending" },
          ],
        )
      end

      # Incremental — the action is NOT decided by the tap itself; the executor
      # decides it once every row is resolved. No blocked Mac hook waits on these.
      it "enqueues the executor with the tapped ids, leaving the action pending and the Mac hook alone" do
        action = proposal_action

        expect(Familiar::ProposalExecutorJob).to receive(:perform_later).with(action.id, [1])
        expect(MacAgent).not_to receive(:notify_action_decision)

        post :respond_action, params: { request_id: action.request_id, value: [1] }

        expect(response).to be_successful
        expect(action.reload).to be_pending
      end

      # A list card settles each tick in the request, so the answer it sends
      # back already carries the row's new state.
      it "ticks and unticks a list card's row in the request", :aggregate_failures do
        allow(WebPushNotifications).to receive(:send_to_familiar)
        allow(MonitorChannel).to receive(:broadcast_to)
        allow(Familiar::CompanionRelay).to receive(:conversation_for).and_return(familiar_convo)
        list = create(:list, name: "Before Bed", user: user)
        create(:list_item, list: list, name: "Lock the back door")
        Familiar::ListChecklist.post!(user: user, list: list.reload, text: "Before Bed")
        action = ConversationAction.where(user: user, talent_name: "familiar_proposals").last

        expect(Familiar::ProposalExecutorJob).not_to receive(:perform_later)
        post :respond_action, params: { request_id: action.request_id, toggle: 1, checked: true }, as: :json

        expect(response.parsed_body["buttons"].first["status"]).to eq("executed")
        expect(list.reload.list_items).to be_empty

        post :respond_action, params: { request_id: action.request_id, toggle: 1, checked: false }, as: :json

        expect(response.parsed_body["buttons"].first["status"]).to eq("pending")
        expect(list.reload.list_items.pluck(:name)).to eq(["Lock the back door"])
      end

      it "puts back what an unticked row did when it is ticked on again", :aggregate_failures do
        allow(ActionEventNotifier).to receive(:notify)
        allow(MonitorChannel).to receive(:broadcast_to)
        tea = {
          "id"          => 1,
          "label"       => "Tea",
          "talent_name" => "log_event",
          "payload"     => { "name" => "Tea" },
          "status"      => "pending",
        }
        action = ConversationAction.create_request!(
          user:         user,
          conversation: familiar_convo,
          kind:         :custom,
          talent_name:  "familiar_proposals",
          multi_select: true,
          buttons:      [tea],
        )
        Familiar::ProposalExecutor.perform(action.id, [1])
        logged = -> { ActionEvent.where(user: user, name: "Tea").count }

        post :respond_action, params: { request_id: action.request_id, dispel: 1 }, as: :json
        row = response.parsed_body["buttons"].first
        expect(row).to include("status" => "dispelled", "recastable" => true)
        expect(logged.call).to eq(0)

        post :respond_action, params: { request_id: action.request_id, recast: 1 }, as: :json
        row = response.parsed_body["buttons"].first
        expect(row).to include("status" => "executed", "dispellable" => true)
        expect(row).not_to have_key("recastable")
        expect(logged.call).to eq(1)
      end
    end

    # An editable form posts VALUES, not row ids, so it can't lean on the
    # id-lookup safety the other shapes get incidentally — validation is the
    # whole job of this branch.
    context "with a familiar_form action" do
      let(:familiar_convo) { user.conversations.create!(name: "b", mode: :familiar) }
      let(:summons) {
        Summons.create!(user: user, answer_type: :single, question: "How many calories?", options: [
          { "type" => "text", "default" => "shake", "question" => "Notes" },
          { "type" => "text", "default" => "",      "question" => "Calories" },
          # A single pick can't go in empty, where a text field can.
          { "type" => "select", "choices" => %w[Breakfast Lunch], "question" => "Meal" },
        ])
      }

      before {
        allow(MonitorChannel).to receive(:broadcast_to)
        allow(::Arcana).to receive(:invoke).and_return(true)
      }

      def form_action(answers = {})
        Familiar::FormAction.post!(
          user: user, conversation: familiar_convo,
          talent: Familiar::Talents[:answer_summons], payload: { id: summons.id, answers: answers },
        )
      end

      it "submits the values the person sent" do
        action = form_action("Calories" => "240")

        post :respond_action, params: {
          request_id: action.request_id, form: { "Notes" => "shake", "Calories" => "180", "Meal" => "Lunch" },
        }

        expect(response).to be_successful
        expect(summons.reload.response).to eq("Notes" => "shake", "Calories" => "180", "Meal" => "Lunch")
      end

      it "answers a half-filled form with 422 and the reasons, keeping it live" do
        action = form_action

        post :respond_action, params: {
          request_id: action.request_id, form: { "Notes" => "shake", "Calories" => "", "Meal" => "" },
        }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(JSON.parse(response.body)["errors"]).to be_present
        expect(action.reload).to be_pending
      end

      it "can't be submitted by someone else" do
        action = form_action("Calories" => "240")
        sign_in create(:user)

        post :respond_action, params: { request_id: action.request_id, form: { "Calories" => "1" } }

        expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
        expect(summons.reload.response).to be_nil
      end
    end

    # The single button on a work/break card. It rides the ordinary decision
    # path, which is what makes a second tap a 409 rather than a second block.
    describe "a work/break block" do
      let(:familiar) { user.conversations.create!(name: "Byte", mode: :familiar, last_message_at: Time.current) }

      around { |example| Sidekiq::Testing.fake! { example.run } }

      before do
        allow(MonitorChannel).to receive(:broadcast_to)
        allow(WebPushNotifications).to receive(:send_to_familiar)
      end

      def card!
        timer = Familiar::TimerCycle.start!(
          user: user, conversation: familiar, seconds: 1800, label: "Cupboards", break_seconds: 600
        )
        Familiar::TimerCycle.on_fired(timer, familiar)
        ConversationAction.where(talent_name: Familiar::TimerCycle::TALENT_NAME).order(:id).last
      end

      it "starts the next block on the tap, and refuses a second tap rather than starting another" do
        action = card!

        expect {
          post :respond_action, params: { request_id: action.request_id, value: "resume" }
        }.to change { user.timers.where(name: "Cupboards").count }.by(1)

        expect(response).to be_successful

        expect {
          post :respond_action, params: { request_id: action.request_id, value: "resume" }
        }.not_to(change { user.timers.count })

        expect(response).to have_http_status(:conflict)
      end
    end
  end
end
