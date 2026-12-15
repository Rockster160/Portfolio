require "rails_helper"

RSpec.describe SpeakWorker do
  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(name: "jarv", mode: :speak) }
  let(:message) {
    convo.messages.create!(
      user:      user,
      direction: :outbound,
      state:     :pending,
      body:      "turn on the kitchen lights",
    )
  }

  it "posts the response into the reply bubble it opened first, and clears the composer's spinner" do
    seen = nil
    allow(::Incantation).to receive(:speak).with(user, message.body) {
      seen = convo.messages.inbound.last&.dup
      "done — kitchen on"
    }

    expect {
      described_class.new.perform(message.id)
    }.to change { convo.messages.inbound.count }.by(1)

    expect(seen).to have_attributes(state: "streaming", body: "")
    reply = convo.messages.inbound.last
    expect(reply).to have_attributes(state: "delivered", body: "done — kitchen on")
    expect(reply.metadata["kind"]).to eq("speak")
    expect(reply.metadata["in_reply_to"]).to eq(message.id)
    expect(message.reload.state).to eq("sent")
  end

  # A bubble left spinning next to an error reads as two things having gone
  # wrong, and a pet left thinking reads as one still running.
  it "replaces the bubble with a failed message and settles the face when Incantation raises" do
    allow(::Incantation).to receive(:speak).and_raise(StandardError, "boom")
    allow(Familiar::ExpressionState).to receive(:settle!)

    expect {
      described_class.new.perform(message.id)
    }.to change { convo.messages.inbound.count }.by(1)

    err = convo.messages.inbound.last
    expect(err.state).to eq("failed")
    expect(err.metadata["error"]).to eq(true)
    expect(convo.messages.inbound.where(state: :streaming)).to be_empty
    expect(Familiar::ExpressionState).to have_received(:settle!).with(convo)
  end

  it "is a no-op for a missing message id" do
    expect { described_class.new.perform(-1) }.not_to raise_error
  end

  # A command can sit on a slow device for a long time, so the thread shows a
  # thinking face and an open bubble while it runs.
  describe "while the command is still running" do
    it "shows that it's in hand before Incantation is called, and settles once the reply is out" do
      order = []
      allow(Familiar::ExpressionState).to receive(:thinking!) { order << :thinking }
      allow(Familiar::ExpressionState).to receive(:settle!) { order << :settle }
      allow(::Incantation).to receive(:speak) { order.push(:command) && "k" }

      described_class.new.perform(message.id)

      expect(order).to eq(%i[thinking command settle])
    end

    it "takes the bubble away when the chip is the whole answer" do
      spell = Spell.create!(user: user, name: "Darkness", attunement: "incant:dark", code: "", enabled: true)
      allow(::Incantation).to receive(:speak) { |_u, _w, &blk|
        blk&.call([spell])
        ""
      }

      described_class.new.perform(message.id)

      expect(convo.messages.inbound.where(state: :streaming)).to be_empty
      expect(convo.messages.inbound.pluck(:body)).to eq(["Called **Darkness**"])
    end
  end

  # A Spell that ran leaves the same receipt a Familiar talent call does, so "did
  # that actually do anything?" is answered by the thread rather than by trusting
  # the sentence underneath it.
  describe "receipts for the spells that ran" do
    let(:spell) {
      Spell.create!(user: user, name: "Garage Door", attunement: "incant:garage", code: "", enabled: true)
    }

    it "files a chip per spell, before the reply" do
      allow(::Incantation).to receive(:speak) { |_u, _w, &blk|
        blk&.call([spell])
        "Opening the garage."
      }

      described_class.new.perform(message.id)

      chip = convo.messages.where("metadata->>'kind' = ?", "familiar_activity").last
      expect(chip.body).to eq("Called **Garage Door**")
      expect(chip.metadata["talent_name"]).to eq("speak_spell")
      expect(chip.metadata["payload"]["spell_name"]).to eq("Garage Door")
      # By created_at, not by id. The reply row is opened BEFORE the command
      # runs so the thread can show a thinking bubble, which puts its id below
      # every chip; its created_at moves to now as it settles, and created_at
      # is what the thread sorts on.
      expect(chip.created_at).to be < convo.messages.where("metadata->>'kind' = ?", "speak").last.created_at
    end

    # Half the enabled `incant:` spells say nothing back — they just do the thing.
    it "says nothing under the receipt when the spell had nothing to say" do
      allow(::Incantation).to receive(:speak) { |_u, _w, &blk|
        blk&.call([spell])
        nil
      }

      described_class.new.perform(message.id)

      expect(convo.messages.where("metadata->>'kind' = ?", "speak")).to be_empty
      expect(convo.messages.where("metadata->>'kind' = ?", "familiar_activity").count).to eq(1)
    end

    # Backstop only. In the real chain no spell matching means Incantation::Talk
    # answers unconditionally ("I don't know how to X, sir."), so this shape
    # shouldn't occur — but a message that vanished is worse than an odd one.
    it "still says something if Incantation ever answers nothing with nothing run" do
      allow(::Incantation).to receive(:speak) { |_u, _w, &blk|
        blk&.call([])
        nil
      }

      described_class.new.perform(message.id)

      expect(convo.messages.inbound.last.body).to eq("(no response)")
    end

    it "files nothing when the words only reached Incantation's own fallbacks" do
      allow(::Incantation).to receive(:speak) { |_u, _w, &blk|
        blk&.call([])
        "Sure."
      }

      chips = -> { convo.messages.where("metadata->>'kind' = ?", "familiar_activity").count }
      expect { described_class.new.perform(message.id) }.not_to change(chips, :call)
    end
  end

  # The dot is the routing marker, not part of what they said.
  it "strips the prefix before Incantation sees it" do
    aside = convo.messages.create!(
      user: user, direction: :outbound, state: :sent, body: ".turn on the kitchen lights",
    )
    expect(::Incantation).to receive(:speak).with(user, "turn on the kitchen lights").and_return("k")

    described_class.new.perform(aside.id)
  end
end
