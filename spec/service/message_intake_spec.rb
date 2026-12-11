require "rails_helper"

RSpec.describe MessageIntake do
  # One send, one message, however many times the client asks.
  #
  # The client mints a `local_id` per composed message and its outbound queue
  # retries on any uncertain outcome — a dropped response, a PWA backgrounded
  # mid-send, a double-fired tap. queue.js has always documented the other half of
  # that contract as ours: "the server treats a repeat with the same local_id as
  # idempotent." It didn't.
  #
  # Prod 3781/3783: one send, two rows, same local_id and the same client-stamped
  # created_at to the millisecond. Two rows meant two turns, two replies, and
  # "light covers" put on the agenda twice. It had happened once before, in July
  # (1397/1399), and nothing in the thread says which of the pair is real.
  describe "idempotency" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:lid)   { "922cfa6d-ba39-43c4-999c-6aad98724c3d" }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

    def send!(body, local_id: lid, conversation: convo)
      described_class.call(
        user:         user,
        conversation: conversation,
        body:         body,
        metadata:     ({ local_id: local_id } if local_id).to_h,
      )
    end

    # The duplicate turn is what actually cost something: two replies, and the
    # task on the agenda twice.
    it "creates one row and runs one turn when the same send arrives twice, handing the row back" do
      again = nil
      first = send!("Also add light covers")

      expect { again = send!("Also add light covers") }.not_to change(Message, :count)
      expect(again.id).to eq(first.id)
      expect(FamiliarDeliverWorker).to have_received(:perform_async).once
    end

    # A retry can carry different text only if something is badly wrong; the id is
    # the identity, and the row that already exists is the one the thread shows.
    it "keeps the first body when a repeat carries different text" do
      first = send!("Also add light covers")

      expect(send!("something else entirely").id).to eq(first.id)
      expect(first.reload.body).to eq("Also add light covers")
    end

    it "leaves genuinely separate sends alone" do
      send!("first thing", local_id: SecureRandom.uuid)

      expect { send!("second thing", local_id: SecureRandom.uuid) }.to change(Message, :count).by(1)
    end

    # The Mac CLI door (/webhooks/familiar/say) doesn't mint one, and two identical
    # messages typed twice on purpose are two messages.
    it "does not dedupe when there's no local_id at all" do
      send!("ok", local_id: nil)

      expect { send!("ok", local_id: nil) }.to change(Message, :count).by(1)
    end

    # A local_id is only unique within the client that minted it.
    it "scopes the key to the conversation" do
      other = user.conversations.create!(mode: :familiar, name: "Other")
      send!("Also add light covers")

      expect { send!("Also add light covers", conversation: other) }.to change(Message, :count).by(1)
    end

    # Belt and braces for the case the check at the top can't catch: two requests
    # in flight together, both finding nothing. The index is what settles it, and
    # the send still has to come back as delivered rather than a 500.
    it "survives a race that gets past the check" do
      first = send!("Also add light covers")
      allow_any_instance_of(described_class).to receive(:existing_for_local_id).and_return(nil, first)

      expect { expect(send!("Also add light covers").id).to eq(first.id) }
        .not_to change(Message, :count)
    end
  end

  # What the SENDER's own bubble says about their message.
  #
  # It used to be posted `pending` and flipped to `sent` by TurnDispatcher, which
  # is when the worker picks it up — so "…" meant "a Sidekiq job hasn't started",
  # and the HTTP response to the send carried that stale snapshot. Whichever of
  # the two routes landed second won, the websocket usually got there first, and
  # the echo then repainted the bubble back to sending. It stayed there: nothing
  # broadcasts that message again. The familiar would be mid-reply above a message still
  # showing as pending.
  describe "state" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
    end

    def send!(body)
      described_class.call(user: user, conversation: convo, body: body)
    end

    it "counts as sent the moment the server has it" do
      expect(send!("what's on my agenda?")).to be_sent
    end

    it "still hands the turn to Familiar" do
      message = send!("what's on my agenda?")

      expect(FamiliarDeliverWorker).to have_received(:perform_async).with(message.id)
    end

    # The order the client needs: their bubble settles first, and the pet starts
    # thinking after, as its own separate signal.
    it "confirms the message before it says Familiar is thinking" do
      seen = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_u, payload|
        seen << (payload.dig(:data, :kind) == :message ? :message : :other)
      }
      allow(Familiar::ExpressionState).to receive(:transition!) { seen << :thinking }

      send!("hello")

      expect(seen.first).to eq(:message)
      expect(seen).to include(:thinking)
    end

    # The one case where it legitimately isn't going anywhere yet.
    it "says queued instead when Familiar is asleep" do
      allow(Familiar::SleepGuard).to receive(:sleeping?).and_return(true)

      expect(send!("hello")).to be_queued
      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
    end

    describe "the turn that follows" do
      # Not a bare greeting: the pet waves back at one of those, which is a
      # broadcast of its own and not a repaint of the message.
      it "leaves an already-sent message alone rather than repainting it" do
        message = send!("add milk to the grocery list")
        allow(Familiar::Oracle::Turn).to receive(:run!).and_return(true)
        allow(Familiar::Compactor).to receive(:should_compact?).and_return(false)

        expect(MonitorChannel).not_to receive(:broadcast_to)
        Familiar::TurnDispatcher.deliver!(message)
      end

      # FamiliarWakeWorker hands a drained message back as `pending`, so the flip
      # still has to happen for that one.
      it "still settles one that came back out of the sleep queue" do
        message = send!("hello")
        message.update!(state: :pending)
        allow(Familiar::Oracle::Turn).to receive(:run!).and_return(true)
        allow(Familiar::Compactor).to receive(:should_compact?).and_return(false)

        Familiar::TurnDispatcher.deliver!(message)

        expect(message.reload).to be_sent
      end
    end
  end

  # "/j" says the rest to Incantation from any thread, and in a Familiar one a bare "."
  # does the same — exactly as if it had been said out loud in the room.
  describe ".speak_aside?" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
      allow(SpeakWorker).to receive(:perform_async)
    end

    def send!(body, as: user, conversation: convo)
      MessageIntake.call(user: as, conversation: conversation, body: body)
    end

    describe "what a prefix means" do
      it "reads a dot in front of unknown words as Incantation" do
        expect(MessageIntake).to be_speak_aside("  .garage door open")
      end

      # The mobile shortcut survives: the period is closer to the space bar than
      # the slash, which is why it was made an alias in the first place.
      it "leaves the known slash verbs alone" do
        [".today", ".rename Foo", ".compact", ".fork", ".sessions", ".pwd"].each { |body|
          expect(MessageIntake).to be_slash_command(body)
          expect(MessageIntake).not_to be_speak_aside(body)
        }
      end

      # An unknown verb after a slash is the Mac's to answer or refuse, and always
      # has been. Only the dot changed meaning.
      it "never reads a slash as Incantation" do
        expect(MessageIntake).not_to be_speak_aside("/garage door open")
        expect(MessageIntake).to be_slash_command("/nonsense")
      end

      it "hands Incantation the words without the marker" do
        expect(MessageIntake.speak_words(" .garage door open ")).to eq("garage door open")
      end

      it "reads /j and /speak as Incantation, with the verb dropped too" do
        ["/j garage door open", "/speak garage door open", ".j garage door open"].each { |body|
          expect(MessageIntake).to be_speak_command(body)
          expect(MessageIntake.speak_words(body)).to eq("garage door open")
        }
      end

      # There is nothing to say. FamiliarController answers this one with a usage
      # line rather than sending Incantation an empty command.
      it "is not an Incantation command with no words after it" do
        expect(MessageIntake).not_to be_speak_command("/j")
        expect(MessageIntake).not_to be_speak_command("/speak  ")
      end
    end

    describe "dispatch" do
      it "sends it to Incantation instead of Familiar, marking the bubble as Incantation's" do
        expect(send!(".garage door open").metadata["kind"]).to eq("speak")
        expect(SpeakWorker).to have_received(:perform_async)
        expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      end

      it "still sends an ordinary message to Familiar" do
        send!("garage door open")

        expect(FamiliarDeliverWorker).to have_received(:perform_async)
        expect(SpeakWorker).not_to have_received(:perform_async)
      end

      # Nothing gets first refusal on a "." — or the same words would do two
      # different things depending on which thread they were typed in.
      it "is not swallowed by the timer fast path" do
        expect(::Familiar::Timers).not_to receive(:quick_set!)

        send!(".5m pasta")
        expect(SpeakWorker).to have_received(:perform_async)
      end

      it "is not swallowed by the armed stash latch" do
        allow(::Familiar::Stash).to receive(:armed_category).and_return("thought")
        expect(::Familiar::Stash).not_to receive(:capture!)

        send!(".garage door open")
        expect(SpeakWorker).to have_received(:perform_async)
      end

      # Incantation drives the house, the car and the printer. /mode already refuses a
      # familiar-only member a speak thread; a prefix must not be the way around it.
      it "does nothing for anyone but the owner" do
        other = create(:user)
        theirs = other.conversations.create!(mode: :familiar, name: "Theirs")

        send!(".garage door open", as: other, conversation: theirs)
        send!("/j garage door open", as: other, conversation: theirs)
        expect(SpeakWorker).not_to have_received(:perform_async)
      end

      # A shell is full of leading dots — `./bin/setup`, `.env`, any relative
      # path — and not one of them is a house command. The aside is for the
      # thread you're having a conversation in; everywhere else, ask by name.
      it "leaves a dot alone outside a Familiar thread" do
        shell = user.conversations.create!(mode: :bash, name: "Shell")

        send!("./bin/setup", conversation: shell)
        expect(SpeakWorker).not_to have_received(:perform_async)
      end

      it "still reaches Incantation by name from a shell thread" do
        shell = user.conversations.create!(mode: :bash, name: "Shell")

        expect(send!("/j garage door open", conversation: shell).metadata["kind"]).to eq("speak")
        expect(SpeakWorker).to have_received(:perform_async)
      end
    end
  end

  # "Idea:" and "Note:" say where a message goes, so no model decides it.
  describe "a filing prefix" do
    let(:user)  { User.me }
    let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(FamiliarDeliverWorker).to receive(:perform_async)
      allow(SpeakWorker).to receive(:perform_async)
    end

    def send!(body, conversation: convo)
      MessageIntake.call(user: user, conversation: conversation, body: body)
    end

    def held
      user.lore.kind_stash.pluck(:content)
    end

    it "holds an idea without its prefix, and runs the sorting turn" do
      send!("Idea: a rain gauge on the greenhouse")

      expect(held).to eq(["a rain gauge on the greenhouse"])
      seed = convo.messages.where("metadata->>'source' = 'stash_response'").sole
      expect(seed.body).to include("a rain gauge on the greenhouse")
    end

    it "files into the bucket armed beforehand" do
      ::Familiar::Stash.arm!(convo, :work)
      send!("idea:  standup bot")

      expect(user.lore.kind_stash.sole.category).to eq("work")
    end

    it "answers a note with a receipt and no turn" do
      message = send!("Note: that timer should have been 15 minutes")

      expect(message.metadata["kind"]).to eq("audit_note")
      expect(FamiliarDeliverWorker).not_to have_received(:perform_async)
      expect(convo.messages.inbound.pluck(:body)).to eq(["📝 Noted for the audit"])
      expect(held).to be_empty
    end

    it "is only the first word" do
      send!("my idea: a rain gauge")
      send!("Ideas are cheap")
      send!("Note:")

      expect(held).to be_empty
      expect(convo.messages.where("metadata->>'kind' = 'audit_note'")).to be_empty
      expect(FamiliarDeliverWorker).to have_received(:perform_async).exactly(3).times
    end

    it "means nothing outside a Familiar thread" do
      shell = user.conversations.create!(mode: :claude, name: "Claude")
      allow(MacAgent).to receive(:deliver)
      send!("Note: check the logs", conversation: shell)

      expect(shell.messages.sole.metadata["kind"]).not_to eq("audit_note")
    end
  end
end
