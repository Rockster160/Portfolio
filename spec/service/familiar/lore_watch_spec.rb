require "rails_helper"

# A follow-up a chore or a logged event would settle, watching for it.
RSpec.describe Familiar::LoreWatch do
  let(:user) { create(:user) }
  let!(:chore) { create(:chore, created_by_user: user, name: "Trim Fae's Nails") }
  let!(:lore) {
    user.lore.create!(
      kind:     :followup,
      content:  "Fae's nails are long enough to catch on the carpet and need trimming.",
      severity: 20,
    )
  }

  before do
    described_class.bust_scope_cache!
    allow(FamiliarLoreWatchWorker).to receive(:perform_async)
  end

  def completed(name)
    ::Arcana.invoke(user, :chore_completion, { action: "completed", chore_name: name })
  end

  it "takes another look once the chore it waits on is done, and stops watching", :aggregate_failures do
    described_class.arm!(lore, condition: "chore", target: "trim fae's nails")

    completed("Trim Fae's Nails")

    expect(FamiliarLoreWatchWorker).to have_received(:perform_async).with(lore.id, "You finished Trim Fae's Nails")
    expect(described_class.watch_of(lore.reload)).to be_nil
  end

  it "keeps waiting through other chores" do
    described_class.arm!(lore, condition: "chore", target: "Trim Fae's Nails")

    completed("Dishes")

    expect(FamiliarLoreWatchWorker).not_to have_received(:perform_async)
  end

  it "stops watching once the follow-up is closed" do
    described_class.arm!(lore, condition: "chore", target: "Trim Fae's Nails")
    lore.update!(status: :done)
    described_class.bust_scope_cache!

    completed("Trim Fae's Nails")

    expect(FamiliarLoreWatchWorker).not_to have_received(:perform_async)
  end

  it "refuses a chore they don't have, saying so" do
    expect {
      described_class.arm!(lore, condition: "chore", target: "Walk the Llama")
    }.to raise_error(/no chore called "Walk the Llama"/)
  end

  it "is armed by the background pass" do
    convo = user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    box   = Familiar::Compile::Toolbox.new(user: user, conversation: convo, messages: [])

    said = box.call("watch_for", { "id" => lore.id, "when" => "chore", "target" => "Trim Fae's Nails" })

    expect(said).to eq("##{lore.id} watching: next time you finish Trim Fae's Nails")
  end
end
