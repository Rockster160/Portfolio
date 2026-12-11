require "rails_helper"

# The printer verbs that aren't about a file (preheat, cool, home), so none of
# them falls through to `print_again` and starts hardware.
RSpec.describe "printer_control" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:talent) { Familiar::Talents[:printer_control] }
  let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  it "runs the action without choosing a file and reports what the printer said", :aggregate_failures do
    expect(PrinterCommand).to receive(:command).with("preheat").and_return("Pre-heating your printer")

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
