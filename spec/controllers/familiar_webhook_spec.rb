require "rails_helper"

# The Mac agent's side of Familiar, plus the photo endpoint Home Assistant posts to. Every one
# of these is authenticated by the shared secret rather than a session.
RSpec.describe WebhooksController, type: :controller do
  let(:user) { User.me }
  let(:secret) { "test-secret" }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("MAC_AGENT_SECRET").and_return(secret)
    request.env["HTTP_X_MAC_AGENT_SECRET"] = secret
  end

  def image(type: "image/png", name: "chart.png", bytes: "pretend-png-bytes")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, original_filename: name)
  end

  it "refuses every Mac endpoint without the shared secret" do
    request.env["HTTP_X_MAC_AGENT_SECRET"] = "wrong"
    message = user.messages.create!(direction: :inbound, state: :streaming, body: "hel")
    convo = user.conversations.create!(name: "target", mode: :claude)

    [
      -> { post :familiar_create, params: { user_id: user.id, body: "nope" } },
      -> { patch :familiar_update, params: { id: message.id, body: "x" } },
      -> { post :familiar_say, params: { user_id: user.id, body: "nope" } },
      -> { get :familiar_replies, params: { user_id: user.id, id: message.id } },
      -> { get :familiar_agenda, params: { user_id: user.id, range: "today" } },
      -> { get :familiar_weather, params: { user_id: user.id } },
      -> { patch :familiar_update_conversation, params: { id: convo.id, metadata: {} } },
      -> { post :familiar_photo, params: { files: [image] } },
    ].each do |call|
      expect { call.call }.not_to change(Message, :count)
      expect(response).to have_http_status(:unauthorized)
    end
    expect(message.reload.body).to eq("hel")
  end

  describe "POST #familiar_create" do
    it "creates an inbound message, broadcasts, and pushes on :delivered" do
      expect(MonitorChannel).to receive(:broadcast_to).with(user, hash_including(channel: :familiar))
      expect(WebPushNotifications).to receive(:send_to_familiar).with(hash_including(users: [user]))

      expect {
        post :familiar_create, params: {
          user_id:     user.id,
          in_reply_to: 42,
          body:        "Got: hello",
          metadata:    { handler: "placeholder" },
        }
      }.to change { user.messages.inbound.count }.by(1)

      expect(response).to be_successful
      msg = user.messages.inbound.last
      expect(msg.body).to eq("Got: hello")
      expect(msg.metadata["in_reply_to"].to_s).to eq("42")
      expect(msg).to be_delivered
    end

    it "starts in :streaming state without firing a push notification" do
      expect(MonitorChannel).to receive(:broadcast_to)
      expect(WebPushNotifications).not_to receive(:send_to_familiar)

      post :familiar_create, params: { user_id: user.id, body: "typing…", state: "streaming" }

      msg = user.messages.inbound.last
      expect(msg).to be_streaming
      expect(msg.delivered_at).to be_nil
    end

    it "attaches files, allowing an empty body, and includes them in the broadcast" do
      broadcasted = nil
      allow(MonitorChannel).to receive(:broadcast_to) { |_u, payload| broadcasted = payload }
      allow(WebPushNotifications).to receive(:send_to_familiar)

      post :familiar_create, params: { user_id: user.id, body: "", files: [image] }

      expect(response).to be_successful
      msg = user.messages.inbound.last
      expect(msg.files.map { |f| f.filename.to_s }).to eq(["chart.png"])
      wire = broadcasted.dig(:data, :message)
      expect(wire[:attachments].size).to eq(1)
      expect(wire[:attachments].first).to include(content_type: "image/png", filename: "chart.png")
    end

    it "400s an empty body with no attachments" do
      post :familiar_create, params: { user_id: user.id, body: "" }
      expect(response).to have_http_status(:bad_request)
    end

    # The Mac's hints about where a reply belongs can both be wrong, so a reply never lands in a
    # companion thread and a stale in_reply_to is ignored.
    describe "routing a reply the Mac has mis-addressed" do
      # The main thread is a companion and is the primary one; Moss is a second companion beside
      # it. `home` first, so it is the older id.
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
        post :familiar_create, params: { user_id: user.id, body: "Read the whole window." }.merge(params)
        user.messages.inbound.last.conversation
      end

      # A reply answers something just said; anything older is the Mac replaying state.
      it "refuses a companion thread, named or reached by in_reply_to, and a weeks-old in_reply_to",
        :aggregate_failures do
        stale = moss.messages.create!(user: user, direction: :outbound, state: :sent, body: "hi")
        old = user.conversations.create!(mode: :claude, name: "OCS", last_message_at: 3.weeks.ago)
        ancient = old.messages.create!(
          user:       user,
          direction:  :outbound,
          state:      :sent,
          body:       "Turn the fan to high, please",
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

      # The fallback is the primary thread, which is a companion, not the newest non-companion
      # thread on the account.
      it "falls back to the primary thread rather than to whatever was most recent" do
        newest = user.conversations.create!(mode: :claude, name: "Lore", last_message_at: 1.minute.from_now)

        expect(landed_in({})).to eq(home)
        expect(newest.messages.count).to eq(0)

        Conversation.pin_primary!(moss)
        expect(landed_in({})).to eq(moss)
      end
    end
  end

  describe "PATCH #familiar_update" do
    let!(:message) {
      user.messages.create!(direction: :inbound, state: :streaming, body: "hel", metadata: { source: "ai" })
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
      # Form params arrive as strings, and metadata is opaque jsonb, so nothing coerces them.
      expect(message.metadata).to include("source" => "ai", "chunks" => "5")
    end

    # Late files ride the same request as the transition, and the push still goes out.
    it "fires a push titled with the message itself on the transition to :delivered, with late files" do
      captured = nil
      allow(WebPushNotifications).to receive(:send_to_familiar) { |payload| captured = payload }

      patch :familiar_update, params: {
        id:    message.id,
        body:  "It's a good time for dishes",
        state: "delivered",
        files: [image(name: "late.png")],
      }

      message.reload
      expect(message).to be_delivered
      expect(message.delivered_at).to be_present
      expect(message.files.map { |f| f.filename.to_s }).to eq(["late.png"])
      expect(captured[:title]).to eq("It's a good time for dishes")
      expect(captured[:body]).to be_nil
    end

    it "404s an unknown id" do
      patch :familiar_update, params: { id: 999_999, body: "x" }
      expect(response).to have_http_status(:not_found)
    end
  end

  # The mirror of familiar_create: that posts a message as the familiar, this one posts as the
  # person and lets Familiar take a real turn on it (the Mac `tell` CLI, a cron job, an Arcana
  # bash step). It goes through MessageIntake, so it behaves exactly like one typed in the PWA.
  describe "POST #familiar_say" do
    let!(:familiar_convo) {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: 1.hour.ago)
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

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

    # Nobody typed this, so it belongs where the person reads (the primary thread), not in the
    # newest live one `default_for` answers with.
    it "lands in the primary Familiar thread, following it once another is chosen" do
      newer = user.conversations.create!(mode: :familiar, name: "Later", last_message_at: Time.current)
      # Checked before the post, because landing a message bumps its thread's activity.
      expect(Conversation.default_for(user)).to eq(newer)

      post :familiar_say, params: { user_id: user.id, body: "hello" }

      expect(familiar_convo.messages.outbound.count).to eq(1)
      expect(newer.messages.outbound.count).to eq(0)

      Conversation.pin_primary!(newer)
      post :familiar_say, params: { user_id: user.id, body: "hello" }

      expect(newer.messages.outbound.count).to eq(1)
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

    it "rejects an empty body rather than posting a blank bubble" do
      post :familiar_say, params: { user_id: user.id, body: "   " }

      expect(response).to have_http_status(:bad_request)
      expect(familiar_convo.messages.count).to eq(0)
    end

    # The reason this shares MessageIntake with the PWA: "5m pasta" from a CLI gets the instant
    # timer, not a model round trip.
    it "takes the timer fast path the same way a typed message does" do
      allow(::Familiar::Timers).to receive(:quick_set!)

      post :familiar_say, params: { user_id: user.id, body: "5m pasta" }

      expect(::Familiar::Timers).to have_received(:quick_set!)
      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      expect(familiar_convo.messages.outbound.last).to be_sent
    end

    # `tell --hidden alarm`. The metadata arrives as a JSON string in a form field, the seam where
    # a boolean can turn into the word "true", and both readers of the flag are strict: the
    # `readable` scope compares against 'true' and the PWA drops on `=== true`. The client is
    # what drops hidden rows, so the wire payload is where the flag has to survive.
    it "keeps --hidden a boolean on the record and the wire, keeps the source, and still acts",
      :aggregate_failures do
      allow(::Familiar::Alarms).to receive(:quick_ring!)

      post :familiar_say, params: { user_id: user.id, body: "alarm", metadata: { hidden: true }.to_json }

      message = familiar_convo.messages.outbound.last
      expect(message.metadata["hidden"]).to be(true)
      expect(message.as_wire[:metadata]["hidden"]).to be(true)
      expect(message.metadata["source"]).to eq("cli")
      expect(::Familiar::Alarms).to have_received(:quick_ring!)
      end

    it "queues instead of dispatching while Familiar is asleep" do
      allow(::Familiar::SleepGuard).to receive(:sleeping?).and_return(true)

      post :familiar_say, params: { user_id: user.id, body: "you awake?" }

      expect(familiar_convo.messages.outbound.last).to be_queued
      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
    end

    # What `tell --wait` decides on: a turn has a reply to wait for, a fast path and a held
    # message don't.
    it "says whether a turn's reply is on its way" do
      allow(::Familiar::Timers).to receive(:quick_set!)

      post :familiar_say, params: { user_id: user.id, body: "what's on my agenda?" }
      expect(response.parsed_body["turn"]).to be(true)

      post :familiar_say, params: { user_id: user.id, body: "5m pasta" }
      expect(response.parsed_body["turn"]).to be(false)

      allow(::Familiar::SleepGuard).to receive(:sleeping?).and_return(true)
      post :familiar_say, params: { user_id: user.id, body: "you awake?" }
      expect(response.parsed_body["turn"]).to be(false)
    end
  end

  describe "GET #familiar_replies" do
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
    let(:asked) { convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "hi") }

    def reply(state: :delivered, **metadata)
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     state,
        body:      "said #{metadata}",
        metadata:  metadata.stringify_keys,
      )
    end

    def fetch
      get :familiar_replies, params: { user_id: user.id, id: asked.id }
      response.parsed_body
    end

    it "is answered once the turn's reply lands, not while it streams", :aggregate_failures do
      streaming = reply(state: :streaming, in_reply_to: asked.id)
      expect(fetch["answered"]).to be(false)
      expect(fetch["replies"].pluck("id")).to eq([streaming.id])

      streaming.update!(state: :delivered)
      expect(fetch["answered"]).to be(true)
      expect(fetch["message"]["id"]).to eq(asked.id)
    end

    it "leaves out another message's reply, hidden rows and anything earlier" do
      reply
      asked
      card = reply
      mine = reply(in_reply_to: asked.id)
      reply(in_reply_to: asked.id + 100)
      reply(hidden: true)

      expect(fetch["replies"].pluck("id")).to eq([card.id, mine.id])
    end

    it "counts a reply the turn hid as the end of the wait" do
      reply(in_reply_to: asked.id, hidden: true, silent: true)

      expect(fetch).to include("answered" => true, "replies" => [])
    end

    it "404s a message that isn't there" do
      get :familiar_replies, params: { user_id: user.id, id: 0 }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET #familiar_agenda" do
    it "returns a compact body + count for a range, or for a free-form q run through AgendaItem.query" do
      get :familiar_agenda, params: { user_id: user.id, range: "upcoming" }
      expect(response).to be_successful
      expect(JSON.parse(response.body)).to include(
        "range" => "upcoming",
        "count" => a_kind_of(Integer),
        "body"  => a_kind_of(String),
      )

      get :familiar_agenda, params: { user_id: user.id, q: "is:today" }
      expect(response).to be_successful
      expect(JSON.parse(response.body)["range"]).to eq("is:today")
    end

    it "400s on an unknown range" do
      get :familiar_agenda, params: { user_id: user.id, range: "yesteryear" }
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "GET #familiar_weather" do
    it "returns 503 when there's no forecast to be had" do
      allow(WeatherService).to receive(:summary).and_return(nil)
      get :familiar_weather, params: { user_id: user.id }
      expect(response).to have_http_status(:service_unavailable)
    end
  end

  describe "PATCH #familiar_update_conversation" do
    it "merges metadata rather than replacing it" do
      convo = user.conversations.create!(
        name:     "target",
        mode:     :claude,
        metadata: { cwd: "/old", claude_session_id: "abc" },
      )

      patch :familiar_update_conversation, params: { id: convo.id, metadata: { cwd: "/new" }.to_json }

      expect(response).to be_successful
      expect(convo.reload.metadata).to include("cwd" => "/new", "claude_session_id" => "abc")
    end

    it "returns 404 for an unknown conversation" do
      patch :familiar_update_conversation, params: { id: -1, metadata: { cwd: "/x" }.to_json }
      expect(response).to have_http_status(:not_found)
    end
  end

  # The doorbell path: Home Assistant posts the snapshot itself and it lands in the Familiar
  # thread as a picture, with no model turn anywhere in the middle.
  describe "POST #familiar_photo" do
    let!(:familiar_convo) { user.conversations.create!(mode: :familiar, name: "Byte") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def snapshot(type: "image/jpeg", name: "doorbell.jpg", bytes: "pretend-jpeg")
      image(type: type, name: name, bytes: bytes)
    end

    def posted = Message.order(:id).last

    # A snapshot that had to wait on a model call is a snapshot of somebody who has already
    # walked away. `as_wire` reads `files`, so the attachment has to be on the message before it
    # is broadcast.
    it "posts the image into the Familiar thread as the pet speaking, broadcast and pushed with its caption",
      :aggregate_failures do
      payloads = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_u, payload| payloads << payload }
      expect(FamiliarDeliverWorker).not_to receive(:perform_async)
      expect(MacAgent).not_to receive(:deliver)

      post :familiar_photo, params: { files: [snapshot], body: "🔔 Someone's at the door" }

      expect(response).to have_http_status(:created)
      expect(posted).to have_attributes(
        conversation: familiar_convo,
        direction:    "inbound",
        state:        "delivered",
        body:         "🔔 Someone's at the door",
      )
      expect(posted.files.map(&:content_type)).to eq(["image/jpeg"])
      expect(posted.metadata).to include("kind" => "familiar", "source" => "photo")
      wire = payloads.last.dig(:data, :message)
      expect(wire[:attachments].map { |a| a[:content_type] }).to eq(["image/jpeg"])
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(
        hash_including(title: "🔔 Someone's at the door"),
      )
      end

    it "still pushes something when the picture arrives with no caption" do
      post :familiar_photo, params: { files: [snapshot] }

      expect(posted.body).to eq("")
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(hash_including(title: be_present))
    end

    # The frame shape's `note` is written for a person and knows things this side can't see:
    # live or from a recording, how far off the requested moment it landed.
    it "captions an uncaptioned frame with the note the shape carries, but keeps an explicit caption" do
      note = "Frame from 12:03:21 PM on Aug 24 (person event)."
      meta = { ok: true, camera: "camera.doorbell_fluent", source: "recording", note: note }.to_json

      post :familiar_photo, params: { files: [snapshot], metadata: meta }

      expect(posted.body).to eq(note)
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(hash_including(title: note))

      post :familiar_photo, params: { files: [snapshot], body: "🔔 Someone's at the door", metadata: meta }

      expect(posted.body).to eq("🔔 Someone's at the door")
    end

    # Two vocabularies, one key: the audit reads `source` for provenance, so a frame calling
    # itself "recording" must not take a doorbell photo out of it.
    it "keeps the whole frame shape, moving its source aside rather than over the familiar's" do
      meta = {
        ok:             true,
        camera:         "camera.doorbell_fluent",
        source:         "recording",
        requested:      "now",
        event:          "doorbell",
        off_by_seconds: 0,
        bytes:          397_994,
      }
      post :familiar_photo, params: { files: [snapshot], metadata: meta.to_json }

      expect(posted.metadata).to include(
        "camera"       => "camera.doorbell_fluent",
        "event"        => "doorbell",
        "requested"    => "now",
        "bytes"        => 397_994,
        "source"       => "photo",
        "frame_source" => "recording",
      )
    end

    it "leaves a hand-labelled source alone when there is no camera in the shape" do
      post :familiar_photo, params: { files: [snapshot], metadata: { source: "hass" }.to_json }

      expect(posted.metadata).to include("source" => "hass")
      expect(posted.metadata).not_to have_key("frame_source")
    end

    # An unmarked thread resolves to the oldest Familiar one, the same rule a reminder or a
    # lookout follows. The owner's claude thread is not where "show me the door" belongs.
    it "picks the self-initiated Familiar thread over a claude one, unless a conversation_id is given" do
      user.conversations.create!(mode: :claude, name: "Claude")
      kitchen = user.conversations.create!(mode: :familiar, name: "Kitchen")

      post :familiar_photo, params: { files: [snapshot] }
      expect(posted.conversation).to eq(familiar_convo)

      post :familiar_photo, params: { files: [snapshot], conversation_id: kitchen.id }
      expect(posted.conversation).to eq(kitchen)
    end

    it "refuses a request carrying no image, a file that isn't one, or an oversized one" do
      stub_const("Message::MAX_UPLOAD_BYTES", 5)

      [
        { body: "🔔 Someone's at the door" },
        { files: [snapshot(type: "application/pdf", name: "doc.pdf", bytes: "pdf")] },
        { files: [snapshot(bytes: "several-bytes")] },
      ].each do |params|
        expect { post :familiar_photo, params: params }.not_to change(Message, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    describe "authenticating with an API key instead of the shared secret" do
      let(:api_key) { user.api_keys.create!(name: "Home Assistant") }

      before { request.env.delete("HTTP_X_MAC_AGENT_SECRET") }

      def authenticate(key)
        request.headers["Authorization"] = "Bearer #{key}"
      end

      # Stamping the key as used is what makes a stale one visible on the keys page.
      it "accepts a valid key, posting into that key's own Familiar thread and stamping it used" do
        authenticate(api_key.key)

        expect {
          post :familiar_photo, params: { files: [snapshot], body: "🔔 Someone's at the door" }
        }.to change { api_key.reload.last_used_at }.from(nil)

        expect(response).to have_http_status(:created)
        expect(posted.conversation).to eq(familiar_convo)
        expect(posted.files.attachments.size).to eq(1)
      end

      # A key is a person, not authority over the house. The shared secret is what speaks for
      # somebody else.
      it "ignores a user_id naming somebody else" do
        other = create(:user)
        other_convo = other.conversations.create!(mode: :familiar, name: "Byte")

        authenticate(api_key.key)
        post :familiar_photo, params: { files: [snapshot], user_id: other.id }

        expect(other_convo.messages.count).to eq(0)
        expect(posted.conversation).to eq(familiar_convo)
      end

      it "refuses a key nobody issued, or one that's been disabled" do
        api_key.update!(enabled: false)

        ["NOT-A-REAL-KEY", api_key.key].each do |key|
          authenticate(key)

          expect { post :familiar_photo, params: { files: [snapshot] } }.not_to change(Message, :count)
          expect(response).to have_http_status(:unauthorized)
        end
      end

      # This controller skips CSRF verification, so if a session cookie were enough any page they
      # happened to be looking at could post into the thread.
      it "refuses a signed-in session with no Authorization header" do
        sign_in user

        expect { post :familiar_photo, params: { files: [snapshot] } }.not_to change(Message, :count)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    # A doorbell ring also reaches Chelsea as one shared row rather than a second copy, so both
    # people are looking at the same frame and a reaction on it is one reaction. She's a literal
    # id in the controller, so the spec stubs it rather than seeding that id.
    describe "a doorbell ring" do
      let(:chelsea) { create(:user, username: "chelsea") }
      let(:bystander) { create(:user, username: "kiddo") }
      # ChoreHousehold adds its owner on create, so an owner already in one reuses it.
      let!(:household) { user.chore_household || ChoreHousehold.create!(name: "Home", owner_user: user) }
      let!(:hers) { chelsea.conversations.create!(mode: :familiar, name: "Moss") }
      let!(:theirs) { bystander.conversations.create!(mode: :familiar, name: "Glimmer") }

      before do
        [chelsea, bystander].each { |member|
          ChoreHouseholdMembership.create!(chore_household: household, user: member, role: :member)
          member.update!(chore_household_id: household.id)
        }
        user.update!(chore_household_id: household.id)
        stub_const("WebhooksController::DOORBELL_SHARE_USER_ID", chelsea.id)
      end

      def ring(extra={})
        meta = {
          camera:       "camera.doorbell_fluent",
          frame_source: "live",
          type:         "rang",
          subject:      "visitor",
          location:     "doorbell",
          rang:         true,
        }.merge(extra)
        post :familiar_photo, params: { files: [snapshot], body: "🔔 Someone is at the door", metadata: meta.to_json }
      end

      def photo(**meta)
        post :familiar_photo, params: { files: [snapshot], metadata: meta.to_json }
      end

      # It goes to her, not to everyone under the roof, and the frame stays in the thread it was
      # posted to.
      it "shares the same frame with her alone, pushed and broadcast to her own thread", :aggregate_failures do
        expect(MessageNotifier).to receive(:notify).with(chelsea, anything)

        expect { ring }.to change(Message, :count).by(1).and change(MessageShare, :count).by(1)

        expect(posted.conversation).to eq(familiar_convo)
        expect(hers.visible_messages).to include(posted)
        expect(hers.messages).to be_empty
        expect(theirs.visible_messages).to be_empty
        expect(MonitorChannel).to have_received(:broadcast_to).with(
          chelsea,
          hash_including(data: hash_including(message: hash_including(conversation_id: hers.id))),
        )
      end

      # The frame shape's own word for a ring: a payload carrying only that, with no `rang` and
      # no `type`, is still a ring.
      it "shares a ring the shape only labelled as a doorbell event" do
        expect {
          photo(camera: "camera.doorbell_fluent", location: "doorbell", event: "doorbell")
        }.to change(MessageShare, :count).by(1)
      end

      # The same camera reports a person merely seen, and waking someone for a person walking past
      # the door is the wrong ping.
      it "does not share a person only seen, a frame from another camera, or a photo with no metadata" do
        doorbell = { camera: "camera.doorbell_fluent", location: "doorbell" }
        [
          -> { photo(**doorbell, subject: "person", detected: true) },
          -> { photo(**doorbell, event: "person") },
          -> { ring(location: "driveway") },
          -> { post :familiar_photo, params: { files: [snapshot] } },
        ].each do |attempt|
          expect { attempt.call }.not_to change(MessageShare, :count)
        end
      end

      # A hardcoded id is a row that can stop existing, and the picture still has to land for the
      # person it was posted for.
      it "still delivers the frame when the id points at nobody" do
        stub_const("WebhooksController::DOORBELL_SHARE_USER_ID", 0)

        expect { ring }.to change(Message, :count).by(1)
        expect(MessageShare.count).to eq(0)
        expect(response).to have_http_status(:created)
      end

      # Posted for her in the first place, it's already in her thread, and a share would show it
      # to her twice.
      it "does not share it back to her when she's the one it was posted for" do
        stub_const("WebhooksController::DOORBELL_SHARE_USER_ID", user.id)

        expect { ring }.not_to change(MessageShare, :count)
      end
    end
  end
end
