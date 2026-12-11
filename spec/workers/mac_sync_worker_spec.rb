require "rails_helper"

RSpec.describe MacSyncWorker do
  it "asks the laptop, which syncs the Mini itself" do
    allow(MacAgent).to receive(:sync).with(:laptop).and_return(true)
    allow(MacAgent).to receive(:sync).with(:mini)

    described_class.new.perform

    expect(MacAgent).not_to have_received(:sync).with(:mini)
  end

  it "asks the Mini directly when the laptop isn't there" do
    allow(MacAgent).to receive(:sync).with(:laptop).and_return(false)
    allow(MacAgent).to receive(:sync).with(:mini).and_return(true)

    described_class.new.perform

    expect(MacAgent).to have_received(:sync).with(:mini)
  end
end
