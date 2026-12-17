require "rails_helper"

# Starting a print goes to the PRINTER first, with whatever words the person
# used. The printer owns its filenames and may hold files that have never run,
# so our own history is the fallback, not the gate — and because the refusal has
# to reach the model in time for it to go looking, print_again reports back
# inside the turn rather than after the reply.
RSpec.describe Familiar::Reprint do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  # Whatever the printer says back, standing in for the HASS script behind the
  # Sigil.
  def printer_says(message)
    casting = instance_double(Arcana::Casting, result: message)
    allow_any_instance_of(Spell).to receive(:execute).and_return(casting)
    casting
  end

  def reprint_sigil!
    user.spells.create!(
      name: "Print Again", attunement: 'sigil("File" TAB String(""))::String',
      code: "a = String.new(\"ok\")::String", familiar_enabled: true
    )
  end

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    reprint_sigil!
  end

  describe ".call" do
    it "hands the printer the words it was given, untouched" do
      printer_says("Printing game_tray-vase.")

      expect_any_instance_of(Spell).to receive(:execute).with(
        hash_including("file" => "game tray"), any_args
      ).and_return(instance_double(Arcana::Casting, result: "Printing game_tray-vase."))

      described_class.call(user: user, file: "game tray")
    end

    it "sends no file at all when they meant the last print" do
      expect_any_instance_of(Spell).to receive(:execute).with({}, any_args)
        .and_return(instance_double(Arcana::Casting, result: "Printing game_tray-vase."))

      expect(described_class.call(user: user, file: nil)[:file]).to be_nil
    end

    # The polarity is the whole safety property. Anything that isn't recognisably
    # a start is UNCLEAR, never a start: a refusal read as a print is announced
    # as one, while an unclear answer just gets quoted back.
    it "reads a start, a refusal, or anything else as unclear off the printer's answer", :aggregate_failures do
      [
        ["Printing game_tray-vase.", :started],
        ["Printer is preheating, but nothing will print - no matching file.", :missed],
        # Reasonable neighbours of the real refusal, in case the script is reworded.
        ["No such file: game tray", :missed],
        ["File not found on the printer", :missed],
        ["Couldn't find a file named game tray", :missed],
        ["cannot match game tray", :missed],
        ["the spool is empty", :unclear],
        ["The printer turned on and is preheating, but I didn't get a print status back.", :unclear],
        ["", :unclear],
      ].each { |said, outcome|
        printer_says(said)
        expect(described_class.call(user: user, file: "game tray")[:outcome]).to eq(outcome), said.inspect
      }
    end

    # The printer does its own matching, so the name it reports back is the real
    # one; an unclear answer names nothing and is quoted back.
    it "picks the filename the printer matched, and quotes an unclear answer", :aggregate_failures do
      printer_says("Printing game_tray-vase.")
      expect(described_class.call(user: user, file: "game tray")[:printed]).to eq("game_tray-vase")

      printer_says("the spool is empty")
      result = described_class.call(user: user, file: "game_tray-vase")
      expect(result[:printed]).to be_nil
      expect(result[:printer_said]).to eq("the spool is empty")
    end

    it "refuses when they have no reprint sigil at all" do
      user.spells.destroy_all

      expect { described_class.call(user: user, file: "x") }.to raise_error(/no reprint sigil/)
    end
  end

  describe "the print_again talent" do
    def send!(payload={})
      Familiar::Oracle::Turn.resolve_talent(
        Familiar::Talents[:print_again],
        { call_id: "call_1", name: :print_again, arguments: payload },
        user: user, conversation: convo,
      )
    end

    def chips
      convo.messages.where("metadata->>'kind' = 'familiar_activity'").order(:id)
    end

    it "settles in the turn so the model sees the printer's answer" do
      printer_says("Printing game_tray-vase.")

      expect(send!(file: "game_tray-vase")[:status]).to eq(:answered)
    end

    # The point of the whole flow: a refusal has to arrive as a refusal, with
    # the next move spelled out, or the model apologises and stops.
    it "tells the model to go find the real name when the printer says no" do
      printer_says("Printer is preheating, but nothing will print - no matching file.")

      result = send!(file: "game tray")
      expect(result[:outcome]).to eq(:missed)
      expect(result[:printer_said]).to include("no matching file")
      expect(result[:how]).to include("print_history")
    end

    # Asked for "game tray", the printer matched `game_tray-vase` and said so.
    # That name is what belongs on the receipt and in the reply.
    it "reports the name the printer matched, not the words they used" do
      printer_says("Printing game_tray-vase.")

      result = send!(file: "game tray")

      expect(result[:printing]).to eq("game_tray-vase")
      expect(chips.last.body).to include("game_tray-vase")
      expect(chips.last.metadata["ok"]).to be(true)
      expect(chips.last.metadata.dig("payload", "file")).to eq("game_tray-vase")
    end

    # Two chips across a retry is the honest record: the printer was asked
    # twice and answered differently.
    it "leaves a chip for a refusal too, marked as one" do
      printer_says("No such file: game tray")

      send!(file: "game tray")

      expect(chips.last.metadata["ok"]).to be(false)
    end

    it "refuses up front when there's no reprint sigil to cast" do
      user.spells.destroy_all

      expect(send![:status]).to eq("failed")
      expect(chips).to be_empty
    end

    # Level-1 talents normally execute in ProposalBuilder after the reply. In a
    # TURN this one has already run inside talent_output, and running it again
    # would start a second print — so it must never be collected as a marker.
    #
    # That guard is Turn#proposal?, asserted here against the real method.
    it "is never collected as a proposal during a turn" do
      turn = Familiar::Oracle::Turn.new(
        convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "print it again"),
        client: FakeFamiliarClient.new([]),
      )

      expect(turn.send(:proposal?, :print_again)).to be(false)
    end

    # A ritual has no turn behind it, so nothing has run and the tap IS the
    # request. One chip, filed by the talent itself.
    it "does run when a ritual asks for it" do
      printer_says("Printing game_tray-vase.")

      result = Familiar::ProposalBuilder.create(
        user: user, message: convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok"),
        markers: [{ talent_name: :print_again, payload: { file: "game_tray-vase" } }]
      )

      expect(result[:auto_ran]).to be(true)
      expect(chips.count).to eq(1)
    end
  end

  # The printer verbs that aren't about a file (preheat, cool, home), so none of
  # them falls through to `print_again` and starts hardware.
  describe "the printer_control talent" do
    let(:talent) { Familiar::Talents[:printer_control] }
    let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }

    it "runs the action without choosing a file and reports what the printer said", :aggregate_failures do
      expect(PrinterCommand).to receive(:command).with(user, "preheat").and_return("Pre-heating your printer")

      result = Familiar::Talents.dispatch(talent, { action: :preheat }, ctx)

      expect(result[:ok]).to be(true)
      expect(result[:data][:printer_said]).to eq("Pre-heating your printer")
      expect(talent[:receipt].call(result[:data], ctx)).to eq("Pre-heating your printer")
    end

    it "refuses an action that isn't one of the three" do
      _payload, errors = Familiar::Talents.validate_payload(talent, { action: "print" })

      expect(errors).not_to be_empty
    end

    it "is safe to replay inside a ritual, unlike print_again", :aggregate_failures do
      expect(Familiar::Talents.ritual_step?(talent)).to be(true)
      expect(Familiar::Talents.ritual_step?(Familiar::Talents[:print_again])).to be(false)
    end
  end
end
