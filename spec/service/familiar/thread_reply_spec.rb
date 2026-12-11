require "rails_helper"

RSpec.describe "Familiar thread replies" do
  # Replying to ONE message instead of to the thread. Which of two completely
  # different things that is depends entirely on what was long-pressed: a
  # relayed message answers the PERSON who sent it, and everything else is an
  # ordinary turn that names what it's about.
  let(:rocco)   { create(:user) }
  let(:chelsea) { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
  let!(:convo) { Conversation.create!(user: rocco, mode: :familiar, name: "Familiar") }

  # The suite runs Sidekiq inline, so a dispatched turn would make a real call.
  around { |example| Sidekiq::Testing.fake! { example.run } }

  before do
    ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :member)
    rocco.update!(chore_household_id: household.id)
    chelsea.update!(chore_household_id: household.id)

    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(Conversation).to receive(:default_theme_for) { |u| u == chelsea ? "moss" : "byte" }
    FamiliarDeliverWorker.clear
  end

  # What Chelsea sent, as it sits in Rocco's thread.
  def relayed(kind: :notify, body: "dinner at 6?", options: [])
    relay = FamiliarRelay.create!(
      from_user:         chelsea,
      to_user:           rocco,
      from_conversation: Familiar::CompanionRelay.conversation_for(chelsea),
      kind:              kind,
      body:              body,
      options:           options,
      status:            :pending,
    )
    Familiar::CompanionRelay.deliver!(relay)
    [relay.reload, convo.messages.where("metadata->>'source' = 'relay'").order(:created_at).last]
  end

  def reply!(body, to:, user: rocco, conversation: convo)
    MessageIntake.call(user: user, conversation: conversation, body: body, reply_to: to&.id)
  end

  describe "replying to something relayed from the other person" do
    it "sends it back verbatim without going near Familiar, leaving their words on screen once", :aggregate_failures do
      _relay, incoming = relayed

      message = reply!("make it 6:30", to: incoming)

      back = FamiliarRelay.where(from_user: rocco, to_user: chelsea).last
      expect(back).to have_attributes(kind: "notify", status: "delivered", body: "make it 6:30")
      expect(FamiliarDeliverWorker.jobs).to be_empty

      landed = back.to_conversation.messages.order(:created_at).last
      expect(landed.body).to eq("make it 6:30")
      expect(landed.metadata.dig("relay_peer", "name")).to eq("Byte")

      # The typed row IS the outgoing record; a second bubble would print it twice.
      expect(convo.messages.where(body: "make it 6:30").count).to eq(1)
      expect(message.reload).to have_attributes(direction: "outbound", state: "sent")
      expect(message.metadata.dig("relay_peer", "name")).to eq("Moss")
      expect(message.metadata["relay_id"]).to eq(back.id)
    end

    # With nothing pinned, `conversation_for` answers her LOWEST-id thread; the
    # twin of the message being answered knows the right one.
    it "goes back to the thread she wrote from, not the first one she owns" do
      first  = Conversation.create!(user: chelsea, mode: :familiar, name: "Moss")
      second = Conversation.create!(user: chelsea, mode: :familiar, name: "Kumoko")
      relay  = FamiliarRelay.create!(
        from_user:         chelsea,
        to_user:           rocco,
        from_conversation: second,
        kind:              :notify,
        body:              "Tell Rocco I say hi!",
        status:            :pending,
      )
      Familiar::CompanionRelay.deliver!(relay)
      incoming = convo.messages.where("metadata->>'source' = 'relay'").order(:created_at).last

      reply!("Hello there!", to: incoming)

      back = FamiliarRelay.where(from_user: rocco, to_user: chelsea).last
      expect(back.to_conversation).to eq(second)
      expect(second.messages.where(body: "Hello there!")).to be_present
      expect(first.messages).to be_empty
    end

    it "needs the relay row itself to ANSWER, and passes a note along without it" do
      relay, incoming = relayed(kind: :ask_open, body: "what do you want for dinner?")
      incoming.update!(metadata: incoming.metadata.except("relay_id"))

      reply!("tacos", to: incoming)

      # The twin names the person, never the question. Their words still reach
      # her; what is lost is the relay closing, which is the honest trade.
      expect(relay.reload.status).to eq("delivered")
      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea).last.body).to eq("tacos")
    end

    it "ANSWERS an open question rather than starting a new thread of its own" do
      relay, incoming = relayed(kind: :ask_open, body: "what do you want for dinner?")

      reply!("tacos", to: incoming)

      expect(relay.reload).to have_attributes(status: "relayed", answer: "tacos")
      # One relay each way, not a second question left hanging open.
      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea)).to be_empty
      expect(FamiliarRelay.open_questions_for(rocco)).to be_empty
    end

    it "answers a question they were asked hours after they were asked it" do
      relay, incoming = relayed(kind: :ask_open, body: "are we leaving at 5:30?")
      # Plenty said since, none of it an answer. An explicit reply reaches past
      # all of it - `passed_over_cutoff` is about a bare "tacos" landing on the
      # wrong question, and pointing at one is not that.
      3.times { |i| convo.messages.create!(user: rocco, direction: :outbound, state: :sent, body: "hm #{i}") }

      reply!("yeah, 5:30 works", to: incoming)

      expect(relay.reload).to have_attributes(status: "relayed", answer: "yeah, 5:30 works")
    end

    it "goes out even while the provider is down, because it never needed it" do
      _relay, incoming = relayed
      Familiar::Outage.down!(detail: "429 insufficient_quota")

      message = reply!("on my way", to: incoming)

      expect(message.reload.state).to eq("sent")
      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea).last.body).to eq("on my way")
    ensure
      Familiar::Outage.clear!
    end

    it "beats the timer parser to the same words" do
      _relay, incoming = relayed(body: "how long on the pasta?")

      expect(Familiar::Timers).not_to receive(:quick_set!)
      reply!("10m", to: incoming)

      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea).last.body).to eq("10m")
    end

    it "sends another note when they reply to one they sent themselves" do
      Familiar::CompanionRelay.pass_along!(from: rocco, to: chelsea, text: "running late", from_conversation: convo)
      copy = convo.messages.where("metadata->>'source' = 'relay_copy'").order(:created_at).last

      reply!("about 20 minutes", to: copy)

      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea).last.body).to eq("about 20 minutes")
    end

    # Bridged rows that predate `relay_id` still carry a twin.
    it "still reaches them when the bridged row predates relay_id, reading the peer off the twin", :aggregate_failures do
      _relay, incoming = relayed
      incoming.update!(metadata: incoming.metadata.except("relay_id"))

      expect(Familiar::ThreadReply.route_for(rocco, incoming)).to include(peer: chelsea, relay: nil)

      reply!("I love you the most!", to: incoming)

      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea).last.body).to eq("I love you the most!")
      expect(FamiliarDeliverWorker.jobs).to be_empty
    end

    it "routes nowhere when the bridge left no partner at all" do
      _relay, incoming = relayed
      incoming.update!(metadata: incoming.metadata.except("relay_id", "relay_twin"))

      reply!("make it 6:30", to: incoming)

      # One of the pre-bridge singletons. It names nobody, so it is an ordinary
      # turn - and the menu won't have offered "Reply to Moss" over it either.
      expect(FamiliarRelay.where(from_user: rocco, to_user: chelsea)).to be_empty
      expect(FamiliarDeliverWorker.jobs.size).to eq(1)
    end
  end

  describe "replying to anything else" do
    let(:said) {
      convo.messages.create!(
        user:      rocco,
        direction: :inbound,
        state:     :delivered,
        body:      "Which calendar - Ours or Work?",
        metadata:  { "kind" => "familiar" },
      )
    }

    it "runs an ordinary turn carrying the quote" do
      message = reply!("the second one", to: said)

      expect(FamiliarDeliverWorker.jobs.size).to eq(1)
      expect(message.metadata["reply_to"]).to include(
        "id" => said.id, "role" => "familiar", "author" => convo.familiar_name,
        "excerpt" => "Which calendar - Ours or Work?"
      )
    end

    it "quotes their own earlier message as theirs" do
      mine = convo.messages.create!(user: rocco, direction: :outbound, state: :sent, body: "grab batteries")

      message = reply!("AA not AAA", to: mine)

      expect(message.metadata["reply_to"]).to include("role" => "self", "author" => "You")
    end

    it "reads a picture with no caption as a picture" do
      photo = convo.messages.create!(user: rocco, direction: :inbound, state: :delivered, body: "")
      photo.files.attach(io: StringIO.new("x"), filename: "shot.png", content_type: "image/png")

      message = reply!("what's that?", to: photo.reload)

      expect(message.metadata.dig("reply_to", "excerpt")).to eq("a picture")
    end

    it "ignores a message from a thread they aren't in" do
      other = Conversation.create!(user: chelsea, mode: :familiar, name: "Hers")
      theirs = other.messages.create!(user: chelsea, direction: :outbound, state: :sent, body: "private")

      message = reply!("hm", to: theirs)

      expect(message.metadata).not_to have_key("reply_to")
    end
  end

  describe "Familiar::ThreadReply.quote" do
    it "names the other household's companion on something they relayed in" do
      _relay, incoming = relayed

      expect(Familiar::ThreadReply.quote(incoming)).to include("author" => "Moss", "role" => "relay_in")
    end

    it "credits the person for the copy of what they sent out" do
      Familiar::CompanionRelay.pass_along!(from: rocco, to: chelsea, text: "running late", from_conversation: convo)
      copy = convo.messages.where("metadata->>'source' = 'relay_copy'").order(:created_at).last

      expect(Familiar::ThreadReply.quote(copy)).to include("author" => "You", "role" => "relay_out")
    end

    it "clips a long message rather than carrying the whole thing forever" do
      long = convo.messages.create!(user: rocco, direction: :outbound, state: :sent, body: "x" * 400)

      expect(Familiar::ThreadReply.quote(long)["excerpt"].length).to eq(Familiar::ThreadReply::EXCERPT_LIMIT)
    end
  end
end
