require "rails_helper"

RSpec.describe FamiliarController, type: :controller do
  let(:rocco) { User.me }

  before do
    allow(MacAgent).to receive(:deliver).and_return(nil)
    sign_in rocco
  end

  describe "GET #list_conversations" do
    # The server-side unread count rides along, so a reload doesn't start at zero.
    it "returns the user's active conversations, newest first, with a default_id and unread counts" do
      one = rocco.conversations.create!(name: "one", mode: :claude, last_message_at: 1.minute.ago, last_read_at: 1.hour.ago)
      two = rocco.conversations.create!(name: "two", mode: :bash,   last_message_at: 5.minutes.ago)
      one.messages.create!(user: rocco, direction: :inbound, state: :delivered, body: "hi")
      one.update_columns(last_message_at: 1.minute.ago)

      get :list_conversations

      expect(response).to be_successful
      payload = JSON.parse(response.body)
      ids = payload["conversations"].map { |c| c["id"] }
      expect(ids.first(2)).to eq([one.id, two.id])
      expect(payload["default_id"]).to eq(one.id)
      expect(payload["conversations"].find { |c| c["id"] == one.id }["unread_count"]).to eq(1)
    end
  end

  describe "POST #read_conversation" do
    let(:convo) {
      rocco.conversations.create!(name: "one", mode: :familiar, last_read_at: 1.hour.ago)
    }

    def landed
      convo.messages.create!(user: rocco, direction: :inbound, state: :delivered, body: "hi")
    end

    it "clears that thread's count and reports the new total" do
      landed
      landed

      post :read_conversation, params: { id: convo.id }

      expect(response).to be_successful
      payload = JSON.parse(response.body)
      expect(payload["unread_count"]).to eq(0)
      expect(payload["unread_total"]).to eq(0)
      expect(convo.reload.unread_count).to eq(0)
    end

    it "leaves other threads counting" do
      other = rocco.conversations.create!(name: "two", mode: :claude, last_read_at: 1.hour.ago)
      other.messages.create!(user: rocco, direction: :inbound, state: :delivered, body: "x")
      landed

      post :read_conversation, params: { id: convo.id }

      expect(JSON.parse(response.body)["unread_total"]).to eq(1)
    end

    # A read is a fact about ONE device's screen. Broadcasting it would take the
    # badge off a phone because a browser at the desk opened the thread.
    it "does not broadcast the change to other clients" do
      expect(controller).not_to receive(:broadcast_convo_change)

      post :read_conversation, params: { id: convo.id }
    end

    it "404s on someone else's conversation" do
      stranger = User.create!(
        username:              "stranger-#{SecureRandom.hex(4)}",
        password:              "abcd1234!",
        password_confirmation: "abcd1234!",
      )
      theirs = stranger.conversations.create!(name: "nope", mode: :familiar)

      post :read_conversation, params: { id: theirs.id }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST #create_conversation" do
    it "creates a claude-mode conversation by default, respecting a known explicit mode" do
      expect {
        post :create_conversation, params: { name: "New chat" }
      }.to change { rocco.conversations.count }.by(1)

      created = JSON.parse(response.body)
      expect(created["name"]).to eq("New chat")
      expect(created["mode"]).to eq("claude")
      expect(response).to have_http_status(:created)

      [["bash", "bash"], ["quantum", "claude"]].each do |mode, stored|
        post :create_conversation, params: { name: "T", mode: mode }
        expect(JSON.parse(response.body)["mode"]).to eq(stored)
      end
    end

    # A new familiar thread seeds its theme from Conversation.default_theme_for.
    it "names a blank familiar conversation after the user's default Familiar, keeping an explicit name" do
      [["byte", nil, "Byte"], ["moss", nil, "Moss"], ["moss", "Groceries", "Groceries"]].each do |theme, name, expected|
        allow(Conversation).to receive(:default_theme_for).and_return(theme)
        post :create_conversation, params: { mode: "familiar", name: name }.compact
        expect(JSON.parse(response.body)["name"]).to eq(expected)
      end
    end
  end

  describe "PATCH #update_conversation" do
    let!(:convo) { rocco.conversations.create!(name: "old", mode: :claude) }

    it "renames a conversation and stashes adopt-session metadata" do
      patch :update_conversation, params: { id: convo.id, name: "renamed", metadata: { claude_session_id: "abc123" } }

      expect(response).to be_successful
      expect(convo.reload.name).to eq("renamed")
      expect(JSON.parse(response.body)["metadata"]["claude_session_id"]).to eq("abc123")
    end
  end

  describe "DELETE #archive_conversation" do
    it "flips archived: true on the record" do
      convo = rocco.conversations.create!(name: "toss", mode: :claude)
      delete :archive_conversation, params: { id: convo.id }
      expect(response).to have_http_status(:no_content)
      expect(convo.reload.archived).to eq(true)
    end
  end

  describe "POST #create_message routing" do
    it "scopes the message to the specified conversation" do
      convo = rocco.conversations.create!(name: "target", mode: :claude)

      expect {
        post :create_message, params: { body: "hi there", conversation_id: convo.id }
      }.to change { convo.messages.outbound.count }.by(1)

      payload = JSON.parse(response.body)
      expect(payload["conversation_id"]).to eq(convo.id)
    end

    it "dispatches Incantation-mode conversations through SpeakWorker" do
      convo = rocco.conversations.create!(name: "jarv", mode: :speak)

      expect(MacAgent).not_to receive(:deliver)
      expect(SpeakWorker).to receive(:perform_async).with(kind_of(Integer))

      post :create_message, params: { body: "turn on the lights", conversation_id: convo.id }
      expect(response).to have_http_status(:created)
    end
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

  describe "GET #messages scoped to conversation" do
    it "filters the history by conversation_id" do
      a = rocco.conversations.create!(name: "A", mode: :claude)
      b = rocco.conversations.create!(name: "B", mode: :claude)
      a.messages.create!(user: rocco, body: "in-a-1", direction: :outbound)
      a.messages.create!(user: rocco, body: "in-a-2", direction: :outbound)
      b.messages.create!(user: rocco, body: "in-b-1", direction: :outbound)

      get :messages, params: { conversation_id: a.id }
      bodies = JSON.parse(response.body)["messages"].map { |m| m["body"] }
      expect(bodies).to match_array(["in-a-1", "in-a-2"])
    end
  end
end
