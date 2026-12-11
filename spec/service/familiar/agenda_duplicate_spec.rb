require "rails_helper"

# The same name on the same calendar at the same minute is a second copy, and
# is refused, however the name was decorated.
RSpec.describe Familiar::AgendaDuplicate do
  let(:agenda) { create(:agenda) }
  let(:at)     { Time.zone.parse("2026-11-28 18:00") }

  before {
    allow(AgendaTravelChainSyncWorker).to receive(:perform_async)
    create(
      :agenda_item,
      agenda:   agenda,
      kind:     :event,
      name:     "Momma Lisa B Day Plans 🎂",
      start_at: at,
      end_at:   at + 2.hours,
    )
  }

  it "finds the row when the names differ only by emoji, case or punctuation", :aggregate_failures do
    expect(described_class.existing(agenda.id, "Momma Lisa B Day Plans", at)).to be_present
    expect(described_class.existing(agenda.id, "momma lisa b-day plans!", at)).to be_present
    expect { described_class.check!(agenda.id, "Momma Lisa B Day Plans", at) }.to raise_error(/already on/)
  end

  it "lets a different name, minute or calendar through", :aggregate_failures do
    expect(described_class.existing(agenda.id, "Yuletide Market", at)).to be_nil
    expect(described_class.existing(agenda.id, "Momma Lisa B Day Plans", at + 1.hour)).to be_nil
    expect(described_class.existing(create(:agenda).id, "Momma Lisa B Day Plans", at)).to be_nil
    expect(described_class.existing(agenda.id, "🎂", at)).to be_nil
  end
end
