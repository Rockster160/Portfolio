require "rails_helper"

# What a typed command does in place of an ordinary message, and what a tap on a card in the
# thread does.
RSpec.describe FamiliarController, type: :controller do
  let(:rocco) { User.me }
  let(:chelsea) { create(:user, id: 58_128) }

  before do
    allow(MacAgent).to receive(:deliver).and_return(nil)
    sign_in rocco
  end

  # A way to cut the thread's history loose without losing anything durable.
  describe "POST #create_message /compact" do
    let(:convo) { rocco.conversations.create!(name: "familiar", mode: :familiar) }

    def say(text)
      convo.messages.create!(
        user: rocco, direction: :inbound, state: :delivered, body: text, metadata: { "kind" => "familiar" },
      )
    end

    def compact!
      post :create_message, params: { body: "/compact", conversation_id: convo.id }
    end

    # A slash command stores no outbound record, so what comes back is an inbound
    # system message the client must not adopt as the sent message's bubble.
    # Familiar::TopicState is the shape of the last few turns in one sentence, so it
    # goes too; durable lore and the thread's notes stay.
    it "hides prior turns, the recap and the topic from the model while keeping durable lore", :aggregate_failures do
      say("something from earlier")
      convo.update!(
        metadata: { "familiar_recap" => "they had a rough week", "familiar_recap_at" => 1.day.ago.iso8601(6) },
        lore:     "keep this thread work-only",
      )
      convo.update_columns(familiar_topic: "planning the greenhouse refit", familiar_topic_at: 1.hour.ago)
      lore = Lore.create!(user: rocco, content: "prefers oat milk")
      expect(Familiar::Oracle::History.build(convo, upto: nil)).not_to be_empty

      expect { compact! }.not_to(change { convo.messages.where("body = 'something from earlier'").count })

      convo.reload
      expect(Familiar::Oracle::History.build(convo, upto: nil)).to be_empty
      expect(convo.metadata).not_to have_key("familiar_recap")
      expect(convo.metadata["familiar_recap_at"]).to be_present
      expect(convo.familiar_topic).to be_nil
      expect(Familiar::Personality.for(rocco, conversation: convo)).not_to include("planning the greenhouse refit")
      expect(lore.reload.content).to eq("prefers oat milk")
      expect(convo.lore).to eq("keep this thread work-only")

      expect(response.parsed_body["direction"]).to eq("inbound")
      expect(response.parsed_body.dig("metadata", "kind")).to eq("system")
      expect(convo.messages.where(direction: :outbound)).to be_empty
    end

    # A `kind: :system` message sits in the pet's bubble, so it names the
    # thread's companion rather than speaking as one.
    it "names the thread's companion in its reply" do
      convo.update!(familiar_theme: "suki")
      say("one")

      compact!

      expect(response.parsed_body["body"]).to include("Suki")
    end

    # `/reset` is the name that describes what it does; the other two are what
    # it was called before.
    it "answers to /reset and /forget the same way" do
      %w[/reset /forget].each { |cmd|
        convo.update!(metadata: {})
        say("something")

        post :create_message, params: { body: cmd, conversation_id: convo.id }

        expect(convo.reload.metadata["familiar_recap_at"]).to be_present, "expected #{cmd} to set a reset point"
        expect(Familiar::Oracle::History.build(convo, upto: nil)).to be_empty
      }
    end

    it "declines outside Familiar mode, answering rather than silently doing nothing" do
      other = rocco.conversations.create!(name: "claude", mode: :claude)

      post :create_message, params: { body: "/compact", conversation_id: other.id }

      expect(response.parsed_body["body"]).to be_present
      expect(other.reload.metadata["familiar_recap_at"]).to be_nil
    end
  end

  # A model round trip costs several seconds, most of the countdown on a short
  # timer, so a plainly-shaped timer request skips the model.
  describe "POST #create_message timer fast path" do
    let(:convo) { rocco.conversations.create!(name: "familiar", mode: :familiar) }

    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

    def send_message(text)
      post :create_message, params: { body: text, conversation_id: convo.id }
    end

    def chip
      convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
    end

    it "sets the timer without waking the model, still posting the person's own message" do
      send_message("5m pasta")

      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      expect(rocco.timers.where(kind: :countdown).sole.name).to eq("pasta")
      expect(chip).to be_present
      expect(convo.messages.where(direction: :outbound).last.body).to eq("5m pasta")
      expect(response).to have_http_status(:created)
    end

    it "hands anything less plainly shaped to the model" do
      send_message("20 minutes of stretching")

      expect(FamiliarDeliverWorker).to have_received(:perform_async)
      expect(rocco.timers.where(kind: :countdown).count).to eq(0)
    end

    it "does not fast-path outside Familiar mode" do
      claude = rocco.conversations.create!(name: "claude", mode: :claude)

      post :create_message, params: { body: "5m", conversation_id: claude.id }

      expect(rocco.timers.where(kind: :countdown).count).to eq(0)
    end
  end

  describe "/mode" do
    it "is refused for Chelsea, who never has a non-familiar conversation dispatched to the Mac" do
      sign_in chelsea
      convo = chelsea.conversations.create!(name: :Familiar, mode: :familiar)
      legacy = chelsea.conversations.create!(name: :Legacy, mode: :claude)
      expect(MacAgent).not_to receive(:deliver)

      post :create_message, params: { conversation_id: convo.id, body: "/mode bash" }
      post :create_message, params: { conversation_id: legacy.id, body: "hi" }

      expect(convo.reload.mode).to eq("familiar")
    end
  end

  describe "/familiar" do
    # Resetting the expression means the new pet never renders a face it lacks.
    it "swaps the pet theme, resets the expression and acks as a slash reply, without the Mac" do
      convo = rocco.conversations.create!(
        name:                :Familiar,
        mode:                :familiar,
        familiar_theme:      "moss",
        familiar_expression: "wink",
      )
      expect(MacAgent).not_to receive(:deliver)

      post :create_message, params: { conversation_id: convo.id, body: "/familiar suki" }

      expect(convo.reload.familiar_theme).to eq("suki")
      expect(convo.familiar_expression).to eq("neutral")
      ack = convo.messages.order(:id).last
      expect(ack.body).to include("Suki")
      expect(ack.metadata["source"]).to eq("slash")
    end

    it "leaves the theme alone but answers for an unknown theme, the same pet, or a non-familiar thread" do
      convo = rocco.conversations.create!(name: :Familiar, mode: :familiar, familiar_theme: "byte")
      claude = rocco.conversations.create!(name: :Legacy, mode: :claude)

      [[convo, "/familiar dragon"], [convo, "/familiar byte"], [claude, "/familiar suki"]].each do |thread, cmd|
        expect {
          post :create_message, params: { conversation_id: thread.id, body: cmd }
        }.to change { thread.messages.inbound.count }.by(1)
        expect(thread.reload.familiar_theme).to eq("byte"), cmd
      end
    end
  end

  # Asking for the briefing by hand.
  describe "/today" do
    let!(:familiar) {
      rocco.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }

    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(ActionCable.server).to receive(:broadcast)
    end

    def send_command(body, conversation: familiar)
      post :create_message, params: { conversation_id: conversation.id, body: body }
    end

    def seeds(conversation = familiar)
      conversation.messages.where("metadata->>'familiar_action' = 'today'")
    end

    # The briefing IS the answer and opens with a greeting, so nothing of its own
    # goes above it; the seed comes back hidden for the client to drop.
    it "posts a hidden hand-run briefing seed the turn can answer, and nothing else", :aggregate_failures do
      expect { send_command("/today") }.to change { seeds.count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(seeds.last.metadata).to have_key("briefing")
      expect(seeds.last.metadata["source"]).to eq("quick_action")
      expect(familiar.messages.where("metadata->>'kind' = 'system'")).to be_empty
      expect(familiar.messages.where(body: "/today")).to be_empty
      body = JSON.parse(response.body)
      expect(body["metadata"]["hidden"]).to be(true)
      expect(body["id"]).to eq(seeds.last.id)
    end

    # Someone typing this at 2am has already answered the question the sleep
    # guard exists to ask. The dispatcher accepts either prefix.
    it "runs even while Familiar is asleep, and answers to the period form" do
      allow(Familiar::SleepGuard).to receive(:sleeping?).and_return(true)

      expect { send_command(".today") }.to change { seeds.count }.by(1)
    end

    context "in a thread that isn't Familiar's" do
      let!(:claude) {
        rocco.conversations.create!(mode: :claude, name: "Claude", last_message_at: Time.current)
      }

      it "answers instead of briefing" do
        expect { send_command("/today", conversation: claude) }.not_to(change { seeds(claude).count })

        expect(claude.messages.last.body).to be_present
      end
    end
  end

  # Starting work on the Mini from the thread, which is the owner's alone.
  describe "builds" do
    let(:convo) { rocco.conversations.create!(name: :Familiar, mode: :familiar) }

    before { allow(FeatureBuildStartWorker).to receive(:perform_async) }

    it "are refused for anyone but the owner" do
      thread = chelsea.conversations.create!(name: :Familiar, mode: :familiar)
      sign_in chelsea

      ["/feature add something", "/q anything", "/audit"].each do |command|
        post :create_message, params: { conversation_id: thread.id, body: command }
      end

      expect(FeatureBuild.count).to eq(0)
    end

    describe "/feature" do
      it "keeps the request as their message, above the one that follows the build" do
        post :create_message, params: {
          conversation_id: convo.id,
          body:            "/feature add build buttons on the requests page",
          local_id:        "local-1",
        }

        build = FeatureBuild.last
        request, status = convo.messages.order(:id).to_a
        expect(build.request).to eq("build buttons on the requests page")
        expect(build.conversation).to eq(convo)
        expect(request).to be_outbound
        expect(request.body).to eq("/feature add build buttons on the requests page")
        expect(request.metadata).to include("feature_build_id" => build.id, "local_id" => "local-1")
        expect(status).to eq(build.message)
        expect(status.body).to include("Starting a Feature Builder", "build buttons on the requests page")
        expect(response.parsed_body["id"]).to eq(request.id)
        expect(FeatureBuildStartWorker).to have_received(:perform_async).with(build.id, build.request)
      end

      it "starts the build with the images sent alongside the command, and shows them on the request" do
        blob = ActiveStorage::Blob.create_and_upload!(
          io: StringIO.new("png"), filename: "mock.png", content_type: "image/png",
        )

        post :create_message, params: {
          conversation_id:       convo.id,
          body:                  "/feature add match this layout",
          attachment_signed_ids: [blob.signed_id],
        }

        build = FeatureBuild.last
        expect(build.images.map(&:blob)).to eq([blob])
        expect(build.message.body).to include("with 1 image")
        expect(convo.messages.find_by(direction: :outbound).files.map(&:blob)).to eq([blob])
      end

      it "takes the request without the `add`, and explains itself when there isn't one" do
        post :create_message, params: { conversation_id: convo.id, body: "/feature dark mode" }
        post :create_message, params: { conversation_id: convo.id, body: "/feature" }

        expect(FeatureBuild.pluck(:request)).to eq(["dark mode"])
        expect(convo.messages.order(:id).last.body).to include("usage")
      end
    end

    describe "/q" do
      it "starts a quick session with the message it was typed under" do
        answer = convo.messages.create!(
          user: rocco, direction: :inbound, state: :delivered, body: "The gate sounded at 9:02.",
        )

        post :create_message, params: {
          conversation_id: convo.id,
          body:            "/q why twice?",
          metadata:        { reply_to: { id: answer.id, excerpt: "The gate" } },
        }

        build = FeatureBuild.last
        expect(build).to be_kind_quick
        expect(build.request).to include("Quick request: why twice?", "typed as a reply to this", "[#{answer.id}]")
        expect(convo.messages.find_by(direction: :outbound).body).to eq("/q why twice?")
      end

      it "is a command after a dot too, like `/audit`, rather than words for Incantation" do
        expect(MessageIntake.slash_command?(".q why twice?")).to be(true)
        expect(MessageIntake.slash_command?(".audit")).to be(true)
      end
    end

    describe "/audit" do
      it "starts an audit build with the note as its focus, under their message" do
        post :create_message, params: {
          conversation_id: convo.id,
          body:            "/audit reminders keep firing twice",
          local_id:        "local-2",
        }

        build = FeatureBuild.last
        request, status = convo.messages.order(:id).to_a
        expect(build).to be_kind_audit
        expect(build.request).to include("**reminders keep firing twice**", "WHERE THE DAY IS")
        expect(request.body).to eq("/audit reminders keep firing twice")
        expect(request.metadata).to include("feature_build_id" => build.id, "local_id" => "local-2")
        expect(status.body).to include("Starting an audit on the Mini")
        expect(FeatureBuildStartWorker).to have_received(:perform_async).with(build.id, "reminders keep firing twice")
      end

      it "runs without a note" do
        post :create_message, params: { conversation_id: convo.id, body: "/audit" }

        build = FeatureBuild.last
        expect(build.title).to eq("Audit of the last 24 hours")
        expect(build.request).to include("judge for yourself")
        expect(FeatureBuildStartWorker).to have_received(:perform_async).with(build.id, nil)
      end
    end
  end

  describe "POST #respond_action" do
    let(:user) { rocco }
    let(:convo) { rocco.conversations.create!(name: "t", mode: :claude) }

    before { allow(MacAgent).to receive(:notify_action_decision).and_return(nil) }

    it "records a single-value decision and updates the message" do
      action = ConversationAction.create_request!(
        user: user, conversation: convo, kind: :permission,
        title: "Bash", buttons: [{ label: "Allow", value: "allow" }, { label: "Deny", value: "deny" }]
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
        multi_select: true
      )

      post :respond_action, params: { request_id: action.request_id, value: ["a", "b"] }

      expect(response).to be_successful
      expect(action.reload.decision["value"]).to eq(["a", "b"])
    end

    it "returns 409 if the action was already decided" do
      action = ConversationAction.create_request!(
        user: user, conversation: convo, kind: :permission,
        buttons: [{ label: "Ok", value: "ok" }]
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
        buttons: [{ label: "Kitchen", value: "kitchen" }]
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
          ]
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
          talent: Familiar::Talents[:answer_summons], payload: { id: summons.id, answers: answers }
        )
      end

      it "submits the values the person sent" do
        action = form_action("Calories" => "240")

        post :respond_action, params: {
          request_id: action.request_id, form: { "Notes" => "shake", "Calories" => "180", "Meal" => "Lunch" }
        }

        expect(response).to be_successful
        expect(summons.reload.response).to eq("Notes" => "shake", "Calories" => "180", "Meal" => "Lunch")
      end

      it "answers a half-filled form with 422 and the reasons, keeping it live" do
        action = form_action

        post :respond_action, params: {
          request_id: action.request_id, form: { "Notes" => "shake", "Calories" => "", "Meal" => "" }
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
          user: user, conversation: familiar, seconds: 1800, label: "Cupboards", break_seconds: 600,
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
