require "rails_helper"

RSpec.describe WebhooksController, type: :controller do
  describe "the webhook" do
    let(:user)   { User.me }
    let(:secret) { "test-secret" }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("MAC_AGENT_SECRET").and_return(secret)
      request.env["HTTP_X_MAC_AGENT_SECRET"] = secret
    end

    describe "POST #familiar_create (simple JSON — backward compatible)" do
      it "creates an inbound message, broadcasts, and pushes on :delivered" do
        expect(MonitorChannel).to receive(:broadcast_to).with(user, hash_including(channel: :familiar))
        expect(WebPushNotifications).to receive(:send_to_familiar).with(hash_including(users: [user]))

        expect {
          post :familiar_create, params: { user_id: user.id, in_reply_to: 42, body: "Got: hello", metadata: { handler: "placeholder" } }
        }.to change { user.messages.inbound.count }.by(1)

        expect(response).to be_successful
        msg = user.messages.inbound.last
        expect(msg.body).to eq("Got: hello")
        expect(msg.metadata["in_reply_to"].to_s).to eq("42")
        expect(msg).to be_delivered
      end

      # The Mac's hints about where a reply belongs can both be wrong, so a reply
      # never lands in a companion thread and a stale in_reply_to is ignored.
      describe "routing a reply the Mac has mis-addressed" do
        # The main thread IS a companion and is the primary one; Moss is a second
        # companion beside it. `home` first, so it is the older id.
        let!(:home) {
          user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: 2.hours.ago)
        }
        let!(:moss) {
          user.conversations.create!(mode: :familiar, name: "Moss", last_message_at: Time.current)
        }

        before do
          allow(MonitorChannel).to receive(:broadcast_to)
          allow(WebPushNotifications).to receive(:send_to_familiar)
        end

        def landed_in(params)
          post(:familiar_create, params: { user_id: user.id, body: "Read the whole window." }.merge(params))
          user.messages.inbound.last.conversation
        end

        # A reply answers something just said; anything older is the Mac
        # replaying state.
        it "refuses a companion thread, named or reached by in_reply_to, and ignores a weeks-old in_reply_to", :aggregate_failures do
          stale = moss.messages.create!(user: user, direction: :outbound, state: :sent, body: "hi")
          old = user.conversations.create!(mode: :claude, name: "OCS", last_message_at: 3.weeks.ago)
          ancient = old.messages.create!(
            user: user, direction: :outbound, state: :sent, body: "Turn the fan to high, please",
            created_at: 3.weeks.ago,
          )

          expect(landed_in(conversation_id: moss.id)).to eq(home)
          expect(landed_in(in_reply_to: stale.id)).to eq(home)
          expect(landed_in(in_reply_to: ancient.id)).to eq(home)
        end

        # The rule is about companion threads, not about distrusting the Mac.
        it "still follows a fresh in_reply_to, or a thread it is allowed to write into", :aggregate_failures do
          other = user.conversations.create!(mode: :claude, name: "OCS", last_message_at: Time.current)
          asked = other.messages.create!(user: user, direction: :outbound, state: :sent, body: "audit this")
          named = user.conversations.create!(mode: :claude, name: "Notes", last_message_at: 1.day.ago)

          expect(landed_in(in_reply_to: asked.id)).to eq(other)
          expect(landed_in(conversation_id: named.id)).to eq(named)
        end

        # The fallback is the primary thread, which is a companion, not the
        # newest non-companion thread on the account.
        it "falls back to the primary thread rather than to whatever was most recent" do
          newest = user.conversations.create!(
            mode: :claude, name: "Lore", last_message_at: 1.minute.from_now,
          )

          expect(landed_in({})).to eq(home)
          expect(newest.messages.count).to eq(0)
        end

        it "follows the primary flag when it moves off the oldest thread" do
          Conversation.pin_primary!(moss)

          expect(landed_in({})).to eq(moss)
        end
      end

      it "starts in :streaming state without firing a push notification" do
        expect(MonitorChannel).to receive(:broadcast_to)
        expect(WebPushNotifications).not_to receive(:send_to_familiar)

        post :familiar_create, params: { user_id: user.id, body: "typing…", state: "streaming" }

        msg = user.messages.inbound.last
        expect(msg).to be_streaming
        expect(msg.delivered_at).to be_nil
      end

      it "401s without the shared secret" do
        request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
        post :familiar_create, params: { user_id: user.id, body: "nope" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "400s an empty body with no attachments" do
        post :familiar_create, params: { user_id: user.id, body: "" }
        expect(response).to have_http_status(:bad_request)
      end
    end

    describe "POST #familiar_create with multipart attachments" do
      let(:image) {
        Rack::Test::UploadedFile.new(
          StringIO.new("pretend-png-bytes"),
          "image/png",
          original_filename: "chart.png",
        )
      }

      it "attaches the file, allows empty body, and includes attachments in the broadcast" do
        broadcasted = nil
        allow(MonitorChannel).to receive(:broadcast_to) { |_u, payload| broadcasted = payload }
        allow(WebPushNotifications).to receive(:send_to_familiar)

        post :familiar_create, params: { user_id: user.id, body: "", files: [image] }

        expect(response).to be_successful
        msg = user.messages.inbound.last
        expect(msg.files.count).to eq(1)
        expect(msg.files.first.filename.to_s).to eq("chart.png")

        wire = broadcasted.dig(:data, :message)
        expect(wire[:attachments].size).to eq(1)
        expect(wire[:attachments].first).to include(content_type: "image/png", filename: "chart.png")
      end
    end

    describe "PATCH #familiar_update (streaming + late attachments)" do
      let!(:message) {
        user.messages.create!(
          direction: :inbound, state: :streaming, body: "hel", metadata: { source: "ai" },
        )
      }

      it "appends body, keeps other metadata, and stays silent while streaming" do
        expect(MonitorChannel).to receive(:broadcast_to)
        expect(WebPushNotifications).not_to receive(:send_to_familiar)

        patch :familiar_update, params: {
          id:       message.id,
          body:     "hello world",
          state:    "streaming",
          metadata: { chunks: 5 },
        }

        message.reload
        expect(message.body).to eq("hello world")
        expect(message).to be_streaming
        # Form params stringify — metadata is opaque jsonb, so we don't coerce.
        expect(message.metadata).to include("source" => "ai", "chunks" => "5")
      end

      it "fires a push titled with the message itself on the transition to :delivered" do
        captured = nil
        allow(WebPushNotifications).to receive(:send_to_familiar) { |payload| captured = payload }

        patch :familiar_update, params: { id: message.id, body: "It's a good time for dishes", state: "delivered" }

        message.reload
        expect(message).to be_delivered
        expect(message.delivered_at).to be_present
        expect(captured[:title]).to eq("It's a good time for dishes")
        expect(captured[:body]).to be_nil
      end

      it "attaches files on update" do
        allow(MonitorChannel).to receive(:broadcast_to)
        image = Rack::Test::UploadedFile.new(StringIO.new("bytes"), "image/png", original_filename: "late.png")

        patch :familiar_update, params: { id: message.id, state: "delivered", files: [image] }

        message.reload
        expect(message.files.count).to eq(1)
        expect(message.files.first.filename.to_s).to eq("late.png")
      end

      it "404s an unknown id" do
        patch :familiar_update, params: { id: 999_999, body: "x" }
        expect(response).to have_http_status(:not_found)
      end

      it "401s without the shared secret" do
        request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
        patch :familiar_update, params: { id: message.id, body: "x" }
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  # The mirror of familiar_create. That posts a message AS the familiar; this posts one as
  # the PERSON and lets Familiar take a real turn on it — the Mac `tell` CLI, a cron
  # job, an Arcana bash step. It goes through MessageIntake, so a message sent
  # this way behaves exactly like one typed in the PWA.
  describe "say" do
    let(:user)   { User.me }
    let(:secret) { "test-secret" }
    let!(:familiar_convo) {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: 1.hour.ago)
    }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("MAC_AGENT_SECRET").and_return(secret)
      request.env["HTTP_X_MAC_AGENT_SECRET"] = secret
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

    describe "POST #familiar_say" do
      it "posts as the person and hands the turn to Familiar" do
        expect {
          post :familiar_say, params: { user_id: user.id, body: "what's on my agenda?" }
        }.to change { familiar_convo.messages.outbound.count }.by(1)

        expect(response).to have_http_status(:created)
        message = familiar_convo.messages.outbound.last
        expect(message.body).to eq("what's on my agenda?")
        expect(message).to be_sent
        expect(FamiliarDeliverWorker).to have_received(:perform_async).with(message.id)
      end

      # The PRIMARY thread, which is a different question from `default_for`
      # (the newest live one) and used to be answered the same way. Nobody typed
      # this — a cron job or the Mac `tell` CLI did — so it belongs where the
      # person reads, not wherever they happened to be last.
      it "lands in the primary Familiar thread, not whatever default_for returns" do
        newer = user.conversations.create!(mode: :familiar, name: "Later", last_message_at: Time.current)
        # Asserted before the post, because landing a message in a thread bumps
        # its activity and would make it the newest by the time we looked.
        expect(Conversation.default_for(user)).to eq(newer)

        post :familiar_say, params: { user_id: user.id, body: "hello" }

        expect(familiar_convo.messages.outbound.count).to eq(1)
        expect(newer.messages.outbound.count).to eq(0)
      end

      it "follows the primary somewhere else once one is chosen" do
        newer = user.conversations.create!(mode: :familiar, name: "Later", last_message_at: Time.current)
        Conversation.pin_primary!(newer)

        post :familiar_say, params: { user_id: user.id, body: "hello" }

        expect(newer.messages.outbound.count).to eq(1)
        expect(familiar_convo.messages.outbound.count).to eq(0)
      end

      it "honours an explicit conversation_id" do
        other = user.conversations.create!(mode: :familiar, name: "Other", last_message_at: Time.current)

        post :familiar_say, params: { user_id: user.id, conversation_id: familiar_convo.id, body: "here please" }

        expect(familiar_convo.messages.outbound.count).to eq(1)
        expect(other.messages.outbound.count).to eq(0)
      end

      # A CLI has no business steering a claude/bash thread on the Mac it ran from.
      it "refuses a conversation that isn't Familiar's" do
        claude = user.conversations.create!(mode: :claude, name: "Code")

        post :familiar_say, params: { user_id: user.id, conversation_id: claude.id, body: "rm -rf" }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(claude.messages.count).to eq(0)
      end

      it "401s without the shared secret" do
        request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
        post :familiar_say, params: { user_id: user.id, body: "nope" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects an empty body rather than posting a blank bubble" do
        post :familiar_say, params: { user_id: user.id, body: "   " }

        expect(response).to have_http_status(:bad_request)
        expect(familiar_convo.messages.count).to eq(0)
      end

      # The whole reason this shares MessageIntake with the PWA: a CLI
      # "5m pasta" should get the instant timer, not a model round trip.
      it "takes the timer fast path the same way a typed message does" do
        allow(::Familiar::Timers).to receive(:quick_set!)

        post :familiar_say, params: { user_id: user.id, body: "5m pasta" }

        expect(::Familiar::Timers).to have_received(:quick_set!)
        expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
        expect(familiar_convo.messages.outbound.last).to be_sent
      end

      # `tell --hidden alarm`. The metadata arrives as a JSON STRING in a form
      # field, so this is the seam where a boolean can turn into the word "true"
      # — and both readers of the flag are strict: the `readable` scope compares
      # against 'true' and the PWA drops on `=== true`.
      describe "--hidden" do
        def say_hidden!(body)
          post :familiar_say, params: {
            user_id:  user.id,
            body:     body,
            metadata: { hidden: true }.to_json,
          }
        end

        # The server sends hidden rows down like any other and the CLIENT drops
        # them (familiar/index.js upsertMessage), so the wire payload is where the
        # flag has to survive.
        it "keeps hidden a boolean on the record and the wire, keeps the source, and still acts", :aggregate_failures do
          allow(::Familiar::Alarms).to receive(:quick_ring!)

          say_hidden!("alarm")

          message = familiar_convo.messages.outbound.last
          expect(message.metadata["hidden"]).to be(true)
          expect(message.as_wire[:metadata]["hidden"]).to be(true)
          expect(message.metadata["source"]).to eq("cli")
          expect(::Familiar::Alarms).to have_received(:quick_ring!)
        end
      end

      it "queues instead of dispatching while Familiar is asleep" do
        allow(::Familiar::SleepGuard).to receive(:sleeping?).and_return(true)

        post :familiar_say, params: { user_id: user.id, body: "you awake?" }

        expect(familiar_convo.messages.outbound.last).to be_queued
        expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      end
    end
  end

  describe "familiar lookups" do
    let(:user)   { User.me }
    let(:secret) { "test-secret" }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("MAC_AGENT_SECRET").and_return(secret)
      request.env["HTTP_X_MAC_AGENT_SECRET"] = secret
    end

    describe "GET #familiar_agenda" do
      it "401s without the shared secret" do
        request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
        get :familiar_agenda, params: { user_id: user.id, range: "today" }
        expect(response).to have_http_status(:unauthorized)
      end

      it "returns a compact body + count for :upcoming" do
        get :familiar_agenda, params: { user_id: user.id, range: "upcoming" }
        expect(response).to be_successful
        json = JSON.parse(response.body)
        expect(json).to include("range" => "upcoming", "count" => a_kind_of(Integer), "body" => a_kind_of(String))
      end

      it "accepts a free-form q that runs through AgendaItem.query" do
        get :familiar_agenda, params: { user_id: user.id, q: "is:today" }
        expect(response).to be_successful
        json = JSON.parse(response.body)
        expect(json["range"]).to eq("is:today")
      end

      it "400s on an unknown range" do
        get :familiar_agenda, params: { user_id: user.id, range: "yesteryear" }
        expect(response).to have_http_status(:bad_request)
      end
    end

    describe "GET #familiar_weather" do
      it "401s without the shared secret" do
        request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
        get :familiar_weather, params: { user_id: user.id }
        expect(response).to have_http_status(:unauthorized)
      end

      # The endpoint is a pass-through of WeatherService with an availability guard.
      it "returns 503 when there's no forecast to be had" do
        allow(WeatherService).to receive(:summary).and_return(nil)
        get :familiar_weather, params: { user_id: user.id }
        expect(response).to have_http_status(:service_unavailable)
      end
    end
  end

  describe "conversations" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(name: "target", mode: :claude, metadata: { cwd: "/old/path" }) }
    let(:secret) { "test-secret-32chars-long" }

    before do
      stub_const("MacAgent::TIMEOUT_SECONDS", 1)
      allow(MacAgent).to receive(:secret).and_return(secret)
      request.headers["X-Mac-Agent-Secret"] = secret
      request.headers["Content-Type"]  = "application/json"
    end

    describe "PATCH #familiar_update_conversation" do
      it "merges metadata rather than replacing it" do
        convo.update!(metadata: { cwd: "/old", claude_session_id: "abc" })

        patch :familiar_update_conversation, params: {
          id:       convo.id,
          metadata: { cwd: "/new" }.to_json,
        }

        expect(response).to be_successful
        convo.reload
        expect(convo.metadata["cwd"]).to eq("/new")
        expect(convo.metadata["claude_session_id"]).to eq("abc")
      end

      it "rejects requests without a valid secret" do
        request.headers["X-Mac-Agent-Secret"] = "wrong"
        patch :familiar_update_conversation, params: { id: convo.id, metadata: {} }
        expect(response).to have_http_status(:unauthorized)
      end

      it "returns 404 for an unknown conversation" do
        patch :familiar_update_conversation, params: { id: -1, metadata: { cwd: "/x" }.to_json }
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
