require "rails_helper"

RSpec.describe Familiar::SummonsDelivery do
  let(:user) { User.me }
  let!(:conversation) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let(:summons) {
    user.summonses.create!(
      question: "Who did: Puppy Down?",
      params:   { source: "ambiguous_chore", chore_name: "Puppy Down", event_id: 51_013 },
      options:  [
        { type: :select, question: "Who did it?", choices: %w[Rockster160 Eve Alchemibluum], default: "" },
        { type: :datetime, question: "When?", default: "2026-08-06T22:01" },
      ],
    )
  }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def message_actions(action)
    action.message.reload.metadata.dig("form", "actions")
  end

  describe ".post!" do
    # Nothing is guessed server-side: a stored value would read as Familiar having
    # decided who did it. A summons that arrives unasked-for needs a way out that
    # isn't answering it.
    it "posts the summons into their Familiar thread as a pushed, answerable form", :aggregate_failures do
      allow(WebPushNotifications).to receive(:send_to_familiar)

      action = described_class.post!(user, summons)

      expect(action.talent_name).to eq(Familiar::FormAction::TALENT_NAME)
      expect(action.conversation_id).to eq(conversation.id)
      expect(action.talent_input["talent_name"]).to eq("answer_summons")
      expect(action.talent_input["payload"]["id"]).to eq(summons.id)

      who = action.buttons.find { |f| f["key"] == "Who did it?" }
      expect(who).to include("type" => "select", "choices" => %w[Rockster160 Eve Alchemibluum], "required" => true)
      expect(who["value"]).to be_blank
      expect(action.buttons.find { |f| f["key"] == "When?" }["value"]).to eq("2026-08-06T22:01")

      message = action.message
      expect(message.body).to eq("Who did: Puppy Down?")
      expect(message.metadata.dig("form", "status")).to eq("pending")
      expect(message_actions(action).pluck("key")).to eq(%w[skip submit])

      expect(WebPushNotifications).to have_received(:send_to_familiar).with(
        title: "Who did: Puppy Down?",
        tag:   "familiar-#{message.id}",
        users: [user],
        data:  hash_including(answer: hash_including(summons_id: summons.id, question: "Who did it?")),
      )
    end

    it "still posts the form when the push can't go out" do
      allow(WebPushNotifications).to receive(:send_to_familiar).and_raise("no subscription")

      expect(described_class.post!(user, summons)).to be_present
    end

    # The event bus can deliver `added` twice, and a second copy of one question
    # is a second thing to dismiss.
    it "replaces an earlier form for the same summons rather than stacking one", :aggregate_failures do
      first  = described_class.post!(user, summons)
      second = described_class.post!(user, summons)

      expect(first.reload).not_to be_pending
      expect(second.reload).to be_pending
      expect(ConversationAction.where(talent_name: Familiar::FormAction::TALENT_NAME).pending.count).to eq(1)
    end

    it "does nothing for an answered summons, someone with no thread, or someone without summonses", :aggregate_failures do
      allow(Familiar::Features).to receive(:enabled?).and_call_original
      allow(Familiar::Features).to receive(:enabled?).with(user, :summons).and_return(false)
      expect(described_class.post!(user, summons)).to be_nil

      allow(Familiar::Features).to receive(:enabled?).with(user, :summons).and_return(true)
      conversation.update!(archived: true)
      expect(described_class.post!(user, summons)).to be_nil

      conversation.update!(archived: false)
      summons.update!(response: { "Who did it?" => "Eve" })
      expect(described_class.post!(user, summons)).to be_nil
    end
  end

  # Some summonses fill their choices in as they're opened, on `summons:load`.
  # The form in the thread runs the same step and rebuilds from what it left.
  describe "refreshing the form" do
    let(:action) { described_class.post!(user, summons) }

    before do
      allow(Arcana).to receive(:invoke).and_call_original
      allow(Arcana).to receive(:invoke).with(user, :summons, anything, auth: :invoke) { |_, _, data|
        next unless data[:state] == :load

        summons.update!(
          question: "Who did: Puppy Up?",
          options:  [{ type: :select, question: "Who did it?", choices: %w[Rockster160 Eve], default: "" }],
        )
      }
    end

    it "asks to be refreshed, then runs the summons' load step and repaints the fields and title", :aggregate_failures do
      expect(action.message.metadata.dig("form", "refresh")).to be(true)

      message = Familiar::FormAction.refresh!(action)

      expect(message.body).to eq("Who did: Puppy Up?")
      expect(message.metadata.dig("form", "fields").pluck("key")).to eq(["Who did it?"])
      expect(action.reload.buttons.first["choices"]).to eq(%w[Rockster160 Eve])
      expect(message.metadata.dig("form", "status")).to eq("pending")
    end

    it "leaves a form that's already been answered alone" do
      action.update!(state: :decided)

      expect(Familiar::FormAction.refresh!(action)).to be_nil
    end

    it "runs the load step once, not again while reading the fields back" do
      action
      loads = 0
      allow(Arcana).to receive(:invoke).with(user, :summons, anything, any_args) { |_, _, data| loads += 1 if data[:state] == :load }

      Familiar::FormAction.refresh!(action)

      expect(loads).to eq(1)
    end
  end

  # A spell changing the summons after the form went out - a guess that took a
  # while - reaches the form on screen, and doesn't run the load step to do it.
  describe "a summons changing while its form is out" do
    let!(:action) { described_class.post!(user, summons) }

    it "repaints the form from the summons as it is now", :aggregate_failures do
      allow(Arcana).to receive(:invoke).and_call_original
      summons.update!(options: summons.options + [{ type: :text, question: "Notes", default: "Left early" }])

      fields = action.message.reload.metadata.dig("form", "fields")
      expect(fields.find { |f| f["key"] == "Notes" }).to include("value" => "Left early")
      expect(action.reload.buttons.pluck("key")).to include("Notes")
      expect(Arcana).not_to have_received(:invoke).with(user, :summons, anything, any_args)
      expect(MonitorChannel).to have_received(:broadcast_to).with(
        user,
        hash_including(data: hash_including(kind: :message)),
      ).at_least(:once)
    end

    it "leaves it alone once the summons is answered" do
      summons.update!(response: { "Who did it?" => "Eve" }, options: [])

      expect(action.message.reload.metadata.dig("form", "fields").pluck("key")).to include("Who did it?")
    end
  end

  # Submitting in the thread has to be worth as much as submitting in the app:
  # same response shape, same completion invocation behind it.
  describe "submitting it from the thread" do
    it "writes the answer onto the summons and invokes its completion", :aggregate_failures do
      action = described_class.post!(user, summons)
      fired  = []
      allow(::Arcana).to receive(:invoke) { |_u, kind, sent| fired << [kind, sent[:state], sent[:status]] }

      result = Familiar::FormAction.submit!(
        action, values: { "Who did it?" => "Eve", "When?" => "2026-08-06T22:01" }
      )

      expect(result[:ok]).to be(true)
      expect(summons.reload.response).to eq("Who did it?" => "Eve", "When?" => "2026-08-06T22:01")
      # The invocation RecordLinks is attuned to to actually complete the chore.
      expect(fired).to include([:summons, nil, :complete])
    end

    it "refuses a name that isn't on the dropdown, or an empty one", :aggregate_failures do
      action = described_class.post!(user, summons)

      ["Somebody", ""].each do |who|
        result = Familiar::FormAction.submit!(action, values: { "Who did it?" => who, "When?" => "2026-08-06T22:01" })
        expect(result[:ok]).to be(false), who.inspect
      end
      expect(summons.reload.response).to be_blank
    end
  end

  # The same question exists in two places at once, so answering it in either
  # has to close it in both.
  describe "settling a form answered elsewhere" do
    def form_of(action)
      action.message.reload.metadata["form"]
    end

    it "shows what was answered, keeps the question in the thread, and stops being answerable", :aggregate_failures do
      action  = described_class.post!(user, summons)
      message = action.message

      # What SummonsController#update does: write the response, invoke.
      summons.update!(response: { "Who did it?" => "Eve", "When?" => "2026-08-06T22:01" })
      ::Arcana.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))

      form = form_of(action)
      expect(form["status"]).to eq("submitted")
      expect(form["fields"].find { |f| f["key"] == "Who did it?" }["value"]).to eq("Eve")
      expect(form["fields"].pluck("key")).to eq(["Who did it?", "When?"])
      expect(action.reload).not_to be_pending
      expect(message.reload.body).to eq("Who did: Puppy Down?")
    end

    # Every skip door destroys the summons and THEN invokes, so the
    # destroy callback gets there first.
    it "closes it with nothing filled in when it's dismissed there", :aggregate_failures do
      action = described_class.post!(user, summons)
      fields = action.buttons

      summons.destroy
      described_class.dispatch(user, :summons, summons.with_arcana_attrs(status: :skip))

      form = form_of(action)
      expect(form["status"]).to eq("submitted")
      expect(form["receipt"]).to eq(described_class::DISCARDED)
      expect(form["fields"]).to eq(fields)
    end

    it "leaves it alone while the summons is only being opened", :aggregate_failures do
      action = described_class.post!(user, summons)

      described_class.dispatch(user, :summons, summons.with_arcana_attrs(state: :load))

      expect(action.reload).to be_pending
      expect(form_of(action)["status"]).to eq("pending")
    end

    it "settles only the form for THAT summons", :aggregate_failures do
      other = user.summonses.create!(question: "How was it?", options: [
        { type: :text, question: "Notes", default: "" },
      ])
      action = described_class.post!(user, summons)
      spared = described_class.post!(user, other)

      summons.update!(response: { "Who did it?" => "Eve", "When?" => "2026-08-06T22:01" })
      described_class.dispatch(user, :summons, summons.with_arcana_attrs(status: :complete))

      expect(action.reload).not_to be_pending
      expect(spared.reload).to be_pending
    end

    # answer_summons fires `summons:complete` from inside the submit, so the
    # settler is handed the very form being submitted. If it took it, both would
    # claim the deferred queue and run whatever was behind it twice.
    it "stands down when the thread is the one submitting it", :aggregate_failures do
      action = described_class.post!(user, summons)
      seen = nil
      allow(Familiar::FormAction).to(receive(:settle!).and_wrap_original { |orig, *args, **kwargs|
        seen = orig.call(*args, **kwargs)
      })

      Familiar::FormAction.submit!(action, values: { "Who did it?" => "Eve", "When?" => "2026-08-06T22:01" })

      expect(seen).to be(false)
      expect(action.reload.decision["source"]).to eq("user")
    end
  end

  describe ".answered_elsewhere!" do
    it "names the person who answered the way this person knows them, not by username" do
      answerer = create(:user, username: "Alchemibluum")
      user.contacts.create!(name: "Chelsea", nickname: "Chels", friend_id: answerer.id)
      action = described_class.post!(user, summons)

      described_class.answered_elsewhere!(summons, by: answerer, values: { "Who did it?" => "Eve" })

      expect(action.message.reload.metadata.dig("form", "receipt")).to eq("Answered by Chels ✓")
    end
  end

  # A destroy from a script or console invokes nothing, and the
  # form must not be left pointing at a summons that no longer exists.
  describe "a summons that is deleted rather than answered" do
    it "settles its own open form with no invocation, keeping the question to read", :aggregate_failures do
      other = user.summonses.create!(question: "How was it?", options: [
        { type: :text, question: "Notes", default: "" },
      ])
      action  = described_class.post!(user, summons)
      spared  = described_class.post!(user, other)
      message = action.message
      expect(::Arcana).not_to receive(:invoke)

      summons.destroy!

      expect(action.reload).not_to be_pending
      form = message.reload.metadata["form"]
      expect(form["status"]).to eq("submitted")
      expect(form["receipt"]).to eq(described_class::DISCARDED)
      expect(message.body).to eq("Who did: Puppy Down?")
      expect(spared.reload).to be_pending
    end

    # A summons nobody posted is the common case, and a callback that raised on
    # one would take the destroy down with it.
    it "is a no-op when there was never a form" do
      loose = user.summonses.create!(question: "Anything?", options: [])

      expect { loose.destroy! }.not_to raise_error
    end
  end

  # The push a form went out with has nothing left to answer once the form
  # settles, however it settled.
  describe "taking its notification back" do
    let(:other) {
      user.summonses.create!(question: "How was it?", options: [{ type: :text, question: "Notes", default: "" }])
    }

    let(:taken_back) { [] }

    before {
      allow(WebPushNotifications).to receive(:send_to) { |to, payload, **opts|
        taken_back << [to, payload[:tag], opts[:channel]] if payload[:dismiss]
      }
    }

    it "takes back only the settled form's push, from the person it went to, when it's undone" do
      action = described_class.post!(user, summons)
      described_class.post!(user, other)

      summons.destroy!

      expect(taken_back).to eq([[user, "familiar-#{action.message_id}", :familiar]])
    end

    it "takes it back when it's answered somewhere other than the push" do
      action = described_class.post!(user, summons)

      summons.update!(response: { "Who did it?" => "Eve", "When?" => "2026-08-06T22:01" })
      described_class.dispatch(user, :summons, summons.with_arcana_attrs(status: :complete))

      expect(taken_back).to eq([[user, "familiar-#{action.message_id}", :familiar]])
    end
  end

  # Summonses sharing a `queue` param are asked one at a time
  # (Familiar::SummonsQueue); the next is posted when the one ahead is dealt with.
  describe "a queue of forms" do
    before { allow(WebPushNotifications).to receive(:send_to_familiar) }

    def ask(title, queue: :check_in)
      user.summonses.create!(
        question: title,
        params:   { queue: queue }.compact,
        options:  [{ type: :text, question: "Notes", default: "" }],
      )
    end

    def posted?(summons)
      described_class.open_forms(user, summons.id).exists?
    end

    def answer(summons)
      summons.update!(response: { "Notes" => "done" })
      Arcana.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))
    end

    it "asks one at a time, in the order they were made" do
      first  = ask("Period")
      second = ask("Meltdown")

      expect(described_class.post!(user, first)).to be_present
      expect(described_class.post!(user, second)).to be_nil
      expect(posted?(second)).to be(false)

      answer(first)

      expect(posted?(second)).to be(true)
      expect(WebPushNotifications).to have_received(:send_to_familiar).twice
    end

    it "asks the next one when the one ahead is skipped" do
      first  = ask("Period")
      second = ask("Meltdown")
      described_class.post!(user, first)

      first.destroy
      Arcana.invoke(user, :summons, first.with_arcana_attrs(status: :skip))

      expect(posted?(second)).to be(true)
      expect(described_class.open_forms(user, second.id).count).to eq(1)
    end

    it "never holds a summons from another queue, or one with none" do
      ask("Period")

      expect(Familiar::SummonsQueue.waiting?(ask("Who did it?", queue: :chores))).to be(false)
      expect(Familiar::SummonsQueue.waiting?(ask("Who did it?", queue: nil))).to be(false)
    end

    it "pushes only the one being asked when a spell makes several" do
      ::Arcana.cast(
        user,
        <<~'ARCANA',
          firstData = Hash.new({
            firstQueue = Keyval.new("queue", "check_in")::Keyval
          })::Hash
          first = Summons.create("Period", firstData, {
            firstNotes = SummonsQuestion.text("Notes", "")::SummonsQuestion
          }, true)::Summons
          second = Summons.create("Meltdown", firstData, {
            secondNotes = SummonsQuestion.text("Notes", "")::SummonsQuestion
          }, true)::Summons
        ARCANA
      )

      expect(WebPushNotifications).to have_received(:send_to_familiar).once
    end
  end
end
