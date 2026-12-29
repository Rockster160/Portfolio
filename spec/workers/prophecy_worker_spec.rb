require "rails_helper"

RSpec.describe ProphecyWorker do
  it "draws the other series when one can't be" do
    allow(Rails.env).to receive(:production?).and_return(true)
    agenda = create(:agenda, user: create(:user))
    broken, fine = ["Broken", "Fine"].map { |name|
      create(:agenda_schedule, agenda: agenda, kind: :task, name: name, starts_on: Date.current)
    }
    AgendaItem.delete_all
    broken.update_columns(name: "") # rubocop:disable Rails/SkipsModelValidations

    described_class.new.perform

    expect(fine.agenda_items).to be_present
  end
end
