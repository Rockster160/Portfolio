require "rails_helper"

# A message that stands for something OUTSTANDING, and stops standing for it
# when the thing is dealt with. The whole point is that ONE bubble carries the
# condition from noticed to handled — a second message an hour later saying the
# same thing is what this exists to not do.
RSpec.describe Familiar::Omens do
  let(:user) { create(:user) }
  let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Byte") }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
  end

  def frames
    captured = []
    allow(MonitorChannel).to receive(:broadcast_to) { |_u, payload| captured << payload }
    captured
  end

  describe "raising one" do
    it "posts a bubble, pushes, and holds the condition open" do
      omen = described_class.raise!(user: user, key: "gate", body: "The gate is open")

      expect(omen).to be_status_open
      expect(omen.raised_count).to eq(1)
      message = omen.message
      expect(message.body).to eq("The gate is open")
      expect(message.metadata["kind"]).to eq("omen")
      expect(message.metadata.dig("omen", "key")).to eq("gate")
      expect(message.metadata.dig("omen", "status")).to eq("open")
      expect(WebPushNotifications).to have_received(:send_to_familiar).once
    end

    # A job omen links the application it stands for, and the bubble is where
    # that is useful. A lock screen is not a document.
    it "puts a link's words on the lock screen and not its address" do
      described_class.raise!(
        user: user,
        key:  "job:waiting:9",
        body: "Send availability: [Reserv](https://ardesian.com/interviews/9)",
      )

      expect(WebPushNotifications).to have_received(:send_to_familiar).with(
        hash_including(title: "Send availability: Reserv"),
      )
      # The bubble keeps the link itself - that is the half that works.
      expect(Omen.last.message.body).to include("(https://ardesian.com/interviews/9)")
    end

    it "refuses without a key, without words, or without a thread to say it in" do
      expect(described_class.raise!(user: user, key: "  ", body: "words")).to be_nil
      expect(described_class.raise!(user: user, key: "gate", body: "  ")).to be_nil

      allow(Familiar::CompanionRelay).to receive(:conversation_for).and_return(nil)
      expect(described_class.raise!(user: user, key: "gate", body: "words")).to be_nil
      expect(Message.count).to eq(0)
    end

    # The hearth shows this glyph in place of the sentence; the chat keeps the
    # words. A re-raise can also set or change it.
    it "carries an optional icon through to the hearth wire" do
      omen = described_class.raise!(
        user: user, key: "whisper-hungry", body: "Whisper Hungry! 😢", icon: "🍖",
      )

      expect(omen.icon).to eq("🍖")
      expect(omen.strip_wire["icon"]).to eq("🍖")
      # The words are untouched — only the hearth prefers the icon.
      expect(omen.message.body).to eq("Whisper Hungry! 😢")

      described_class.raise!(user: user, key: "whisper-hungry", body: "Still hungry", icon: "🥩")
      expect(omen.reload.icon).to eq("🥩")
    end

    # The hearth's pet holds this face while the condition stands (the laundry
    # gate's "up to no good" look); a re-raise can set or change it.
    it "carries an optional face through to the hearth wire" do
      omen = described_class.raise!(
        user: user, key: "laundry-gate", body: "Laundry gate is open!", expression: "playful",
      )

      expect(omen.expression).to eq("playful")
      expect(omen.strip_wire["expression"]).to eq("playful")

      described_class.raise!(user: user, key: "laundry-gate", body: "Still open", expression: "grin")
      expect(omen.reload.expression).to eq("grin")
    end
  end

  describe "the same condition, seen again" do
    before { described_class.raise!(user: user, key: "gate", body: "The gate is open") }

    it "rewrites the one bubble in place, counts it, and does not buzz again", :aggregate_failures do
      captured = frames
      expect { described_class.raise!(user: user, key: "gate", body: "The gate is still open") }
        .not_to change(Message, :count)

      omen = Omen.open_for(user, "gate")
      expect(omen.raised_count).to eq(2)
      expect(omen.message.reload.body).to eq("The gate is still open")
      expect(omen.message.metadata.dig("omen", "count")).to eq(2)
      expect(WebPushNotifications).to have_received(:send_to_familiar).once

      repaint = captured.select { |f| f.dig(:data, :kind) == :message }.last
      expect(repaint.dig(:data, :update)).to be(true)
    end

    it "counts it again when another run opened it between looking and creating" do
      looked = false
      allow(Omen).to receive(:open_for).and_wrap_original { |original, *args|
        next original.call(*args) if looked

        looked = true
        nil
      }

      expect { described_class.raise!(user: user, key: "gate", body: "The gate is still open") }
        .not_to change(Message, :count)
      expect(Omen.status_open.sole.raised_count).to eq(2)
    end

    it "keeps a different key entirely separate" do
      expect { described_class.raise!(user: user, key: "garage", body: "Garage is open") }
        .to change(Message, :count).by(1)
      expect(Omen.status_open.count).to eq(2)
    end
  end

  describe "resolving one" do
    before { described_class.raise!(user: user, key: "gate", body: "The gate is open") }

    it "rewrites the bubble it already owns, in silence, rather than adding a second" do
      expect { described_class.resolve!(user: user, key: "gate", body: "Gate is shut") }
        .not_to change(Message, :count)

      omen = Omen.for_key("gate").first
      expect(omen).to be_status_resolved
      expect(omen.resolved_at).to be_present
      expect(omen.message.reload.body).to eq("Gate is shut")
      expect(omen.message.metadata.dig("omen", "status")).to eq("resolved")
      expect(WebPushNotifications).to have_received(:send_to_familiar).once
    end

    it "keeps its own words when the resolve brings none" do
      described_class.resolve!(user: user, key: "gate")

      expect(Message.last.body).to eq("The gate is open")
      expect(Message.last.metadata.dig("omen", "status")).to eq("resolved")
    end

    # How a check that runs on a schedule tells "I just cleared something" from
    # "it was already fine", without keeping track itself.
    it "answers nil when nothing was open under that key" do
      described_class.resolve!(user: user, key: "gate")

      expect(described_class.resolve!(user: user, key: "gate")).to be_nil
      expect(described_class.resolve!(user: user, key: "never-raised")).to be_nil
    end

    it "opens a fresh one, with its own bubble, if the condition comes back" do
      described_class.resolve!(user: user, key: "gate")

      expect { described_class.raise!(user: user, key: "gate", body: "Open again") }
        .to change(Message, :count).by(1)
      expect(Omen.for_key("gate").count).to eq(2)
      expect(Omen.open_for(user, "gate").raised_count).to eq(1)
    end
  end

  it "refuses a second open one under the same key" do
    described_class.raise!(user: user, key: "gate", body: "The gate is open")

    duplicate = Omen.new(
      user: user, conversation: conversation, key: "gate", body: "again",
      status: :open, raised_at: Time.current, last_raised_at: Time.current
    )

    expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  # Words in the thread the person can see and will ask about. Left out of
  # history, the honest answer to "what was that about the gate?" is that no
  # such message exists - the same blindness the relay bridges had.
  it "is replayed to the model as something Familiar said" do
    described_class.raise!(user: user, key: "gate", body: "The gate is open")

    history = Familiar::Oracle::History.build(conversation, upto: nil)

    expect(history.to_json).to include("The gate is open")
  end

  # An omen nobody deals with is worse than one nobody sees: while it stands
  # open it owns its key, so every later occurrence lands on the same buried
  # bubble instead of announcing itself.
  describe "letting go of one" do
    let!(:omen) { described_class.raise!(user: user, key: "gate", body: "The gate is open") }

    it "closes it without claiming the condition cleared" do
      described_class.dismiss!(user: user, id: omen.id)

      expect(omen.reload).to be_status_dismissed
      expect(omen.resolution).to be_nil
      expect(omen.message.reload.metadata.dig("omen", "status")).to eq("dismissed")
    end

    it "frees the key, so the next occurrence opens fresh and buzzes again" do
      described_class.dismiss!(user: user, id: omen.id)

      expect { described_class.raise!(user: user, key: "gate", body: "Open again") }
        .to change(Message, :count).by(1)
      expect(WebPushNotifications).to have_received(:send_to_familiar).twice
    end

    it "reaches nothing that isn't theirs and still open" do
      expect(described_class.dismiss!(user: create(:user), id: omen.id)).to be_nil
      described_class.resolve!(user: user, key: "gate")
      expect(described_class.dismiss!(user: user, id: omen.id)).to be_nil
    end
  end

  describe "what is still standing" do
    it "lists every open one, oldest first, with where its words are" do
      first  = described_class.raise!(user: user, key: "gate", body: "The gate is open")
      second = described_class.raise!(user: user, key: "garage", body: "Garage is open")

      wire = described_class.outstanding_wire(user)

      expect(wire.pluck("key")).to eq(%w[gate garage])
      expect(wire.first["body"]).to eq("The gate is open")
      expect(wire.first["message_id"]).to eq(first.message_id)
      expect(wire.last["conversation_id"]).to eq(second.conversation_id)
    end

    it "drops one the moment it stops being open" do
      described_class.raise!(user: user, key: "gate", body: "The gate is open")
      described_class.resolve!(user: user, key: "gate")

      expect(described_class.outstanding_wire(user)).to be_empty
    end

    it "tells every open surface each time the list changes" do
      captured = frames
      described_class.raise!(user: user, key: "gate", body: "The gate is open")
      described_class.resolve!(user: user, key: "gate")

      strip = captured.select { |f| f.dig(:data, :kind) == :omens }
      expect(strip.length).to eq(2)
      expect(strip.first.dig(:data, :omens).length).to eq(1)
      expect(strip.last.dig(:data, :omens)).to be_empty
    end
  end

  # A repeat while the bubble is fresh is something they were told about
  # minutes ago. A repeat a day later has outlived their memory of it, and going
  # on silently is how one ignored omen eats every occurrence after it.
  describe "a condition that has been standing a long time" do
    it "buzzes again once the last one has aged out" do
      described_class.raise!(user: user, key: "gate", body: "The gate is open")

      travel_to(Omen::PUSH_AGAIN_AFTER.from_now + 1.minute) do
        described_class.raise!(user: user, key: "gate", body: "The gate is STILL open")
      end

      expect(WebPushNotifications).to have_received(:send_to_familiar).twice
      # Still one bubble. The buzz is about the occurrence; the bubble is the
      # condition, and there is only ever one of those.
      expect(Message.count).to eq(1)
      expect(Omen.open_for(user, "gate").raised_count).to eq(2)
    end

    it "stays quiet for a repeat inside the window" do
      described_class.raise!(user: user, key: "gate", body: "The gate is open")

      travel_to(1.hour.from_now) do
        described_class.raise!(user: user, key: "gate", body: "The gate is open")
      end

      expect(WebPushNotifications).to have_received(:send_to_familiar).once
    end
  end

  # The bubble can be deleted from the thread. An omen outliving its message is
  # a lot better than a resolve that raises.
  it "resolves without its bubble rather than blowing up" do
    described_class.raise!(user: user, key: "gate", body: "The gate is open")
    Message.last.destroy!

    expect { described_class.resolve!(user: user, key: "gate") }.not_to raise_error
    expect(Omen.for_key("gate").first).to be_status_resolved
  end

  # A state a wall shows without anyone being told: the bubble and face on the
  # hearth, nothing in the thread, no push, not in the chat strip.
  describe "holding one on the hearth only" do
    def hold!(**opts)
      described_class.hold!(
        user: user, key: "gate-hearth", body: "The gate is open",
        groups: ["Whisper"], expression: "pounce", **opts,
      )
    end

    it "posts nothing and pushes nothing" do
      omen = hold!

      expect(omen).to be_status_open
      expect(omen.message).to be_nil
      expect(omen.hearth_only?).to be(true)
      expect(omen.strip_wire).to include("hearth_only" => true, "expression" => "pounce")
      expect(WebPushNotifications).not_to have_received(:send_to_familiar)
      expect(conversation.messages.count).to eq(0)
    end

    it "changes nothing when held again while it stands" do
      first = hold!
      sent = frames
      again = hold!

      expect(again.id).to eq(first.id)
      expect(again.reload.raised_count).to eq(1)
      expect(sent).to be_empty
    end

    # Two runs of one spell, 90ms apart, both found nothing open and the second
    # create hit the one-open-per-key index (error row 321).
    it "holds the row a run racing it just opened instead of failing" do
      raced = nil
      racing = false
      allow(Omen).to(
        receive(:open_for).and_wrap_original { |original, *args|
          next original.call(*args) if racing

          racing = true
          raced = described_class.hold!(
            user: user, key: "gate-hearth", body: "The gate is open", groups: ["Whisper"],
          )
          nil
        },
      )

      held = hold!

      expect(held.id).to eq(raced.id)
      expect(Omen.where(user: user, key: "gate-hearth").count).to eq(1)
    end

    it "is cleared by resolve, and opens fresh after" do
      first = hold!
      described_class.resolve!(user: user, key: "gate-hearth")

      expect(first.reload).to be_status_resolved
      expect(hold!.id).not_to eq(first.id)
    end

    it "leaves a loud omen under the same key alone" do
      loud = described_class.raise!(user: user, key: "gate-hearth", body: "The gate is open")

      expect(hold!.id).to eq(loud.id)
      expect(loud.reload.hearth_only?).to be(false)
    end
  end

  describe "holding a dream" do
    def dream!(key, body, **opts)
      described_class.hold!(user: user, key: key, body: body, groups: ["Whisper"], dream: true, **opts)
    end

    it "is a quiet hearth-only hold the wire marks as a dream" do
      dream = dream!("food", "Foodies!", icon: "🍖")

      expect(dream.message).to be_nil
      expect(WebPushNotifications).not_to have_received(:send_to_familiar)
      expect(dream.strip_wire).to include("hearth_only" => true, "dream" => true, "icon" => "🍖")
    end

    it "lists the most recently sent first" do
      travel_to(2.minutes.ago) { dream!("food", "Foodies!") }
      dream!("walk", "Walkies!")

      expect(described_class.dreams(user).map(&:key)).to eq(%w[walk food])
    end

    it "moves to the front when it is sent again with new words, not when re-sent unchanged" do
      travel_to(4.minutes.ago) { dream!("food", "Foodies!") }
      travel_to(2.minutes.ago) { dream!("walk", "Walkies!") }

      dream!("food", "Foodies!")
      expect(described_class.dreams(user).map(&:key)).to eq(%w[walk food])

      dream!("food", "Foodies, now!")
      expect(described_class.dreams(user).map(&:key)).to eq(%w[food walk])
    end

    it "leaves ordinary omens out of the dreams" do
      described_class.hold!(user: user, key: "gate", body: "Gate open", groups: ["Whisper"])

      expect(described_class.dreams(user)).to be_empty
    end
  end
end
