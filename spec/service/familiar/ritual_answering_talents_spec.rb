require "rails_helper"

# A ritual has no model turn behind it, so a lookup has nobody to report to
# and is dropped. Talents that answer AND act (`cast_sigil`,
# `print_again`) must still run, and carry their answer up to the person.
RSpec.describe "Rituals that call answering talents" do
  let(:user) { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def chips
    convo.messages.where("metadata->>'kind' = 'familiar_activity'").order(:created_at)
  end

  def run(markers)
    Familiar::ProposalBuilder.run_markers!(
      user: user, conversation: convo, markers: markers, body: "Lighting up **Yoga Lamp**",
    )
  end

  # "nothing in it ran" is the pet's own line now (Familiar::VoiceLines), one of
  # several per theme, so ask the table rather than pinning a phrasing.
  def gave_up?(body)
    Familiar::VoiceLines.lines_for(convo.familiar_theme, :ritual_empty).any? { |line| body.include?(line[:say]) }
  end

  def reply
    convo.messages.where("metadata->>'kind' = 'familiar_reply'").order(:created_at).last
  end

  describe "one that acts — the kiosk lamp" do
    let!(:spell) {
      user.spells.create!(
        name:             "HASS Light",
        attunement:       %(sigil("Action" TAB ["on" "off"]("on") BR "Target" TAB ["yoga_bedside"]("yoga_bedside"))::String),
        code:             "",
        enabled:          true,
        familiar_enabled: true,
      )
    }
    let(:markers) {
      [{ talent_name: :cast_sigil, payload: { name: "HASS Light", action: "on", target: "yoga_bedside" } }]
    }

    before do
      casting = instance_double(CastLog, result: "Turned on yoga_bedside")
      allow_any_instance_of(Spell).to receive(:execute).and_return(casting)
    end

    # The talent posts its own chip from inside `execute`; run_auto must not
    # stack a vaguer one under it.
    it "runs it, without giving up, leaving exactly the talent's own receipt", :aggregate_failures do
      expect_any_instance_of(Spell).to receive(:execute)
        .and_return(instance_double(CastLog, result: "Turned on yoga_bedside"))

      run(markers)

      expect(gave_up?(reply.body)).to be(false)
      expect(chips.count).to eq(1)
      expect(chips.last.body).to include("HASS Light")
    end
  end

  # A toggle's answer is the only way the person learns which way it went.
  describe "an answer the person needs" do
    let!(:spell) {
      user.spells.create!(
        name:             "Toggle Garage",
        attunement:       %(sigil("Direction" TAB ["open" "close" "toggle"])::String),
        code:             "",
        enabled:          true,
        familiar_enabled: true,
      )
    }
    let(:markers) {
      [{ talent_name: :cast_sigil, payload: { name: "Toggle Garage", direction: "toggle" } }]
    }

    def answering(text)
      allow_any_instance_of(Spell).to receive(:execute).and_return(instance_double(CastLog, result: text))
    end

    # Verbatim: the spell wrote a sentence for a person to read.
    it "says what the spell said, verbatim, on the ritual's own message", :aggregate_failures do
      answering("Closing the garage now. It takes a few seconds.")

      run(markers)

      expect(reply.body).to start_with("Lighting up **Yoga Lamp**")
      expect(reply.body).to end_with("Closing the garage now. It takes a few seconds.")
    end

    # Most talents return bookkeeping, not words. Nothing to add is not the same
    # as something to add that happens to be empty.
    it "leaves the line alone when the spell returned nothing" do
      answering("")

      run(markers)

      expect(reply.body).to eq("Lighting up **Yoga Lamp**")
    end
  end

  # The header exists so a step has something to hang under and so silence
  # doesn't read as nothing happening. Once the answer has said what happened,
  # that job is done.
  describe "a header the answer has already said" do
    let!(:spell) {
      user.spells.create!(
        name:             "Whisper Sound",
        attunement:       %(sigil("Sound" TAB String)::String),
        code:             "",
        enabled:          true,
        familiar_enabled: true,
      )
    }
    let(:markers) {
      [{ talent_name: :cast_sigil, payload: { name: "Whisper Sound", sound: "nap" } }]
    }

    def run_titled(body)
      allow_any_instance_of(Spell).to receive(:execute)
        .and_return(instance_double(CastLog, result: "Playing the nap sound on Whisper"))
      Familiar::ProposalBuilder.run_markers!(user: user, conversation: convo, markers: markers, body: body)
    end

    it "drops it, leaving the answer to speak" do
      run_titled("Whisper nap sound.")

      expect(reply.body).to eq("Playing the nap sound on Whisper")
    end

    # Only when it adds nothing. A header naming something the answer doesn't
    # is the line that tells them which ritual just went.
    it "keeps a header that says something of its own" do
      run_titled("Lighting up **Yoga Lamp**")

      expect(reply.body).to eq("Lighting up **Yoga Lamp**\n\nPlaying the nap sound on Whisper")
    end
  end

  # The half of the guard that was right, and has to stay right: with no model
  # turn there is nobody for a lookup to report to, and a chip saying a query
  # ran tells the person nothing they can act on.
  describe "one that only answers — a lookup" do
    let(:markers) { [{ talent_name: :check_weather, payload: {} }] }

    it "is still dropped, leaving no receipt behind", :aggregate_failures do
      run(markers)

      expect(gave_up?(reply.body)).to be(true)
      expect(chips.count).to eq(0)
    end
  end
end
