require "rails_helper"

# The last look at a check-in before it goes out, by the background pass's
# model with the background pass's tools.
RSpec.describe Familiar::CheckInReview do
  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }
  let!(:lore) {
    user.lore.create!(
      kind:        :followup,
      content:     "Interview with Brightwheel on Tuesday 15 December 2026.",
      severity:    20,
      relevant_at: 1.day.ago,
      check_in_at: 1.minute.ago,
    )
  }

  before do
    allow(Familiar::CompanionRelay).to receive(:conversation_for).and_return(convo)
    allow(FamiliarCheckInWorker).to receive(:perform_at)
  end

  def answer(*calls)
    tool_calls = calls.each_with_index.map { |(name, args), i|
      { name: name, call_id: "c#{i}", arguments: args.merge("id" => lore.id) }
    }
    rounds = tool_calls.empty? ? [] : [{ tool_calls: tool_calls }]
    fake = FakeFamiliarClient.new(rounds + [{ text: "done" }])
    allow(Familiar::Oracle::Client).to receive(:new).and_return(fake)
    fake
  end

  it "leaves a good question to be asked", :aggregate_failures do
    fake = answer

    expect(described_class.ask?(lore)).to be(true)
    expect(fake.calls.first.input.first[:content]).to include("Interview with Brightwheel")
  end

  it "closes one that no longer needs asking", :aggregate_failures do
    answer(["close_lore", { "status" => "dropped", "note" => "The interview was cancelled." }])

    expect(described_class.ask?(lore)).to be(false)
    expect(lore.reload).to be_status_dropped
    expect(lore.check_in_at).to be_nil
  end

  it "moves one to a better time, with a job waiting for it", :aggregate_failures do
    answer(["set_check_in", { "days" => 3, "note" => "They're away until the weekend." }])

    expect(described_class.ask?(lore)).to be(false)
    expect(lore.reload.check_in_at).to be > 2.days.from_now
    expect(FamiliarCheckInWorker).to have_received(:perform_at).with(lore.check_in_at, lore.id)
  end

  it "asks in the words it was left with", :aggregate_failures do
    answer(["revise_lore", { "content" => "Interview with Brightwheel on Tuesday 15 December 2026, second round." }])

    expect(described_class.ask?(lore)).to be(true)
    expect(lore.reload.content).to include("second round")
  end

  it "writes nothing new" do
    answer(["write_lore", { "kind" => "concept", "content" => "They like Brightwheel." }])

    expect { described_class.ask?(lore) }.not_to change(Lore, :count)
  end

  describe "when what it was watching for happens" do
    it "closes the follow-up the chore finished, told what happened", :aggregate_failures do
      fake = answer(["close_lore", { "status" => "done", "note" => "Trim Fae's Nails was marked done." }])

      described_class.revisit!(lore, happened: "You finished Trim Fae's Nails")

      expect(lore.reload).to be_status_done
      expect(fake.calls.first.input.first[:content]).to start_with("Just happened")
      expect(fake.calls.first.input.first[:content]).to include("You finished Trim Fae's Nails")
    end

    it "gives a follow-up it moved a job for its new time" do
      answer(["set_check_in", { "days" => 5, "note" => "Only the front paws got done." }])

      described_class.revisit!(lore, happened: "You finished Trim Fae's Nails")

      expect(FamiliarCheckInWorker).to have_received(:perform_at).with(lore.reload.check_in_at, lore.id)
    end
  end

  it "lets the check-in go out as before when the model can't be reached" do
    allow(Familiar::Oracle::Client).to receive(:new).and_return(FakeFamiliarClient.new([{ ok: false, error: "down" }]))

    expect(described_class.ask?(lore)).to be(true)
  end
end
