require "rails_helper"

# The third answer. Not doing it, not refusing — saying what you can't do and
# writing it down as a FeatureRequest.
RSpec.describe "request_feature" do
  let(:owner) { User.me }
  let(:eve)   { create(:user) }
  let!(:eve_convo) {
    eve.conversations.create!(mode: :familiar, name: "Suki", last_message_at: Time.current)
  }
  let!(:owner_convo) {
    owner.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }

  let(:talent) { Familiar::Talents[:request_feature] }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
  end

  def ask!(user, convo, title, body)
    ctx = Familiar::TalentContext.new(user, conversation: convo)
    talent[:confirm].call({ title: title, body: body }, ctx)
    talent[:execute].call({ title: title, body: body }, ctx)
  end

  describe "writing one down" do
    it "keeps it against the person who asked, revertably", :aggregate_failures do
      result = nil
      expect {
        result = ask!(eve, eve_convo, "Work/break rhythm", "30 minutes on, 10 off, until 6:30")
      }.to change { FeatureRequest.count }.by(1)

      row = FeatureRequest.last
      expect(row.user).to eq(eve)
      expect(row.conversation).to eq(eve_convo)
      expect(row.title).to eq("Work/break rhythm")
      expect(row).to be_status_open
      expect(result[:revert]).to include(op: "created", model: "FeatureRequest")
    end

    it "refuses one with nothing in it" do
      ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)

      expect { talent[:confirm].call({ title: "", body: "x" }, ctx) }.to raise_error(/no feature/)
      expect { talent[:confirm].call({ title: "x", body: " " }, ctx) }.to raise_error(/no feature/)
    end
  end

  # The person who hits the wall is usually not the person who can close it.
  describe "reaching the one person who can do something" do
    it "tells the owner, in their own thread, with a push", :aggregate_failures do
      expect {
        ask!(eve, eve_convo, "Work/break rhythm", "30 on, 10 off until 6:30")
      }.to change { owner_convo.messages.count }.by(1)

      said = owner_convo.messages.last
      expect(said.body).to include(eve.first_name).and include("Work/break rhythm")
      expect(said.metadata["feature_request_id"]).to eq(FeatureRequest.last.id)
      expect(WebPushNotifications).to have_received(:send_to_familiar)
    end

    it "tells the owner about their own too, with a way to approve it" do
      expect {
        ask!(owner, owner_convo, "Repeating timer", "keep restarting it")
      }.to change { owner_convo.messages.count }.by(1)

      expect(owner_convo.messages.last.metadata["buttons"].pluck("label")).to include("Approve")
    end

    # The row is the point. A delivery that blows up must not take it with it.
    it "still keeps the request when the telling fails" do
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_raise("nope")
      allow(Familiar::Errors).to receive(:report)

      expect {
        ask!(eve, eve_convo, "Work/break rhythm", "30 on, 10 off")
      }.to change { FeatureRequest.count }.by(1)
    end
  end

  # Somebody who keeps hitting the same wall says so more than once, and a list
  # with the same gap on it four times is a list nobody reads.
  describe "asking twice" do
    # The title is what anybody reading the list sees, so it keeps naming the
    # gap it was written for.
    it "adds to the one that's already there, keeping its title", :aggregate_failures do
      ask!(eve, eve_convo, "Work/break rhythm", "30 minutes on, 10 minutes off")

      result = nil
      expect {
        result = ask!(eve, eve_convo, "Work break rhythm", "30 minutes working, 10 minutes resting")
      }.not_to(change { FeatureRequest.count })

      expect(FeatureRequest.last.body).to include("resting")
      expect(result[:title]).to eq("Work/break rhythm")
    end

    # Identical words have nothing to merge, and the result must not read as a
    # filing that landed.
    it "writes nothing for the very same words again, and says so in the result", :aggregate_failures do
      ask!(eve, eve_convo, "Home check before Quiet", "If I'm not home by 12:50, set Quiet for an hour.")
      before = FeatureRequest.last.updated_at

      result = ask!(eve, eve_convo, "Home check before Quiet", "If I'm not home by 12:50, set Quiet for an hour.")

      expect(FeatureRequest.last.updated_at).to eq(before)
      expect(result[:added]).to be(false)
      expect(result[:note]).to be_present
    end

    # One shared word is how unrelated asks collapse into each other — the
    # lesson from cancelled_like, which matched on one and told somebody they'd
    # switched off a reminder they never had.
    it "keeps two different asks apart when they share a word" do
      ask!(eve, eve_convo, "Repeating timer", "a timer that restarts itself")

      expect {
        ask!(eve, eve_convo, "Timer on the lock screen", "show the countdown without opening the app")
      }.to change { FeatureRequest.count }.by(1)
    end

    # Incidental shared words in long bodies must not merge unrelated asks.
    it "keeps a request about an event's notes off a row about running timers" do
      timer = "User wants to attach a follow-on action to the end of a timer while it is " \
              "already running, so the next step happens automatically when the timer completes."
      link  = "They want a reminder 45 minutes before interview events that includes a link to " \
              "the company. I can anchor the reminder but can't attach the link automatically."

      ask!(eve, eve_convo, "Chain actions onto running timers", timer)
      ask!(eve, eve_convo, "Reminder link from event notes", link)

      expect(FeatureRequest.live.pluck(:title)).to contain_exactly(
        "Chain actions onto running timers", "Reminder link from event notes"
      )
    end

    # A merge APPENDS, so judging on the body would make each merge raise the
    # odds of the next.
    it "doesn't get more absorbent each time something is merged into it" do
      ask!(eve, eve_convo, "Work/break rhythm", "30 minutes on, 10 minutes off")
      ask!(eve, eve_convo, "Work break rhythm", "attach a break automatically after each stretch")

      ask!(eve, eve_convo, "Pantry photo search", "find a thing in the pantry from a picture")

      expect(FeatureRequest.live.pluck(:title)).to include("Pantry photo search")
    end

    it "treats a second ask after it shipped as a new one" do
      ask!(eve, eve_convo, "Work/break rhythm", "30 minutes on, 10 minutes off")
      FeatureRequest.last.update!(status: :shipped)

      expect {
        ask!(eve, eve_convo, "Work/break rhythm", "30 minutes on, 10 minutes off")
      }.to change { FeatureRequest.count }.by(1)
    end
  end

  describe "reading the list back" do
    before do
      ask!(eve, eve_convo, "Work/break rhythm", "30 on, 10 off")
      ask!(owner, owner_convo, "Repeating timer", "keep restarting it")
    end

    it "shows the owner the whole house's and everybody else only their own", :aggregate_failures do
      titles = Familiar::FeatureRequests.context_for(owner).map { |r| r[:title] }
      rows = Familiar::FeatureRequests.context_for(eve)

      expect(titles).to contain_exactly("Work/break rhythm", "Repeating timer")
      expect(rows.map { |r| r[:title] }).to eq(["Work/break rhythm"])
      expect(rows.first[:who]).to eq(eve.first_name)
    end

    it "drops the ones that are settled" do
      FeatureRequest.find_by(title: "Repeating timer").update!(status: :declined)

      expect(Familiar::FeatureRequests.context_for(owner).map { |r| r[:title] }).to eq(["Work/break rhythm"])
    end

    it "reaches the model as a context section" do
      built = Familiar::Context.build(owner, owner_convo)

      expect(built[:feature_requests].map { |r| r[:title] }).to include("Repeating timer")
    end
  end

  # CORE, so it can't be withheld from someone without chores or the calendar.
  it "is offered to everyone, since anybody can hit a wall" do
    expect(Familiar::Features.allows_talent?(eve, talent)).to be(true)
  end

  # The request reaches the owner as a card (Familiar::FeatureRequests): Approve,
  # Open feature, and a reply that hands it to a Feature Builder.
  describe "the owner's card" do
    let(:request) {
      FeatureRequest.create!(
        user:  eve,
        title: "Repeating timers",
        body:  "Every 30 minutes, a 10 minute break.",
      )
    }
    let(:card) {
      Familiar::FeatureRequests.notify_owner!(request)
      scope = owner_convo.messages
      scope.find_by("messages.metadata->>'feature_request_id' = ?", request.id.to_s)
    }

    before { allow(FeatureBuildStartWorker).to receive(:perform_async) }

    def reply!(to, body)
      MessageIntake.call(
        user:         owner,
        conversation: owner_convo,
        body:         body,
        metadata:     {},
        reply_to:     to.id,
      )
    end

    describe "the card" do
      it "shows the request with Approve and a link to its row, waiting", :aggregate_failures do
        expect(card.body).to include("Repeating timers", "Every 30 minutes")
        expect(card.metadata["buttons"]).to contain_exactly(
          hash_including("label" => "Approve"),
          hash_including(
            "label" => "Open feature",
            "url"   => "/system/feature_requests#fr-#{request.id}",
          ),
        )
        expect(card.metadata["action_state"]).to eq("pending")
        action = ConversationAction.find_by(request_id: card.metadata["action_request_id"])
        expect(action.expires_at).to be_nil
        expect(WebPushNotifications).to have_received(:send_to_familiar)
      end

      it "says where the request stands once it's decided somewhere else" do
        card
        request.update!(status: :declined)

        expect(card.reload.metadata).to include(
          "action_state"    => "decided",
          "buttons_outcome" => "Declined",
        )
      end
    end

    describe "replying to the card" do
      it "starts a build from the request with the reply as its notes", :aggregate_failures do
        reply = reply!(card, "Keep it in Arcana")

        build = FeatureBuild.last
        expect(build.feature_request).to eq(request)
        expect(build.request).to include("Repeating timers", "Notes: Keep it in Arcana")
        expect(reply.reload.metadata["feature_build_id"]).to eq(build.id)
        expect(request.reload).to be_status_planned
        expect(card.reload.metadata["buttons_outcome"]).to eq("Approved ✓")
      end

      it "goes to the build already working on it, and so does a reply to that reply" do
        first = reply!(card, "Keep it in Arcana")
        build = FeatureBuild.last
        build.update!(status: :running)
        more = stub_request(:post, %r{/familiar/builder\z}).with(
          body: hash_including("action" => "message", "build_id" => build.id),
        ).to_return(status: 200, body: "{}")

        expect {
          reply!(card, "and a sound when the break ends")
          reply!(first, "a quiet one")
        }.not_to(change(FeatureBuild, :count))
        expect(more).to have_been_requested.twice
      end

      it "says plainly when there's nothing to build", :aggregate_failures do
        card
        request.update!(status: :shipped)

        expect { reply!(card, "build it") }.not_to(change(FeatureBuild, :count))
        expect(owner_convo.messages.last.body).to include("Repeating timers", "already shipped")
      end

      it "is only the owner's to build from" do
        expect(Familiar::FeatureRequests.replied_to(eve, card)).to be_nil
      end
    end
  end

  describe "a request to be told when something happens" do
    def resolve(said, called: [])
      output, = Familiar::Oracle::Turn.resolve_call(
        talent,
        {
          name:      :request_feature,
          arguments: { "title" => "Alert at 200", "body" => "Tell them when the nozzle hits 200" },
        },
        user:         owner,
        conversation: owner_convo,
        said:         said,
        called:       Set.new(called),
      )
      output.is_a?(String) ? JSON.parse(output) : output.deep_stringify_keys
    end

    it "isn't filed until the attunement guide has been read, since most things report in" do
      result = resolve("Preheat the printer and let me know when it gets to 200")

      expect(result["status"]).to eq("failed")
      expect(result["error"]).to end_with("file only if nothing does.")
    end

    it "is filed once the guide has been read and showed nothing" do
      result = resolve(
        "Preheat the printer and let me know when it gets to 200",
        called: [:cast_spell, :read_attunement_guide],
      )

      expect(result["status"]).not_to eq("failed")
    end

    it "leaves a request that isn't about watching for something alone" do
      expect(resolve("Can you order me a pizza?")["status"]).not_to eq("failed")
      expect(resolve("Tell me a joke about printers")["status"]).not_to eq("failed")
    end
  end

  describe "a message naming one of their spells" do
    before do
      Spell.create!(
        user:             owner,
        name:             "Venmo",
        attunement:       'sigil("Who" TAB String BR "Amount" TAB Numeric)',
        code:             "// noop",
        enabled:          true,
        familiar_enabled: true,
      )
    end

    def resolve(said, called: [])
      output, = Familiar::Oracle::Turn.resolve_call(
        talent,
        {
          name:      :request_feature,
          arguments: { "title" => "Send Venmo payments", "body" => "Pay Mom $30 on Venmo" },
        },
        user:         owner,
        conversation: owner_convo,
        said:         said,
        called:       Set.new(called),
      )
      output.is_a?(String) ? JSON.parse(output) : output.deep_stringify_keys
    end

    it "isn't filed until that spell has been tried", :aggregate_failures do
      result = resolve("Venmo mom 30 🍜")

      expect(result["status"]).to eq("failed")
      expect(result["error"]).to include("\"Venmo\"", "cast_spell")
    end

    it "is filed once the spell has been tried and couldn't do it" do
      expect(resolve("Venmo mom 30", called: [:cast_spell])["status"]).not_to eq("failed")
    end

    it "leaves a message that only contains the name inside another word alone" do
      expect(resolve("Can you order me some Venmolicious pizza?")["status"]).not_to eq("failed")
    end
  end
end
