require "rails_helper"

RSpec.describe PersonNames do
  let(:viewer) { create(:user) }
  let(:lisa)   { create(:user, username: "lisa88") }

  before { described_class.forget! }

  it "is the username until something better is set, then their nickname, then the viewer's own for them" do
    expect(described_class.for(lisa, viewer: viewer)).to eq("lisa88")

    lisa.update!(nickname: "Lisa")
    expect(described_class.for(lisa, viewer: viewer)).to eq("Lisa")

    viewer.contacts.create!(name: "Lisa Lopez", nickname: "Mom", friend: lisa)
    described_class.forget!
    expect(described_class.for(lisa, viewer: viewer)).to eq("Mom")
    expect(described_class.for(lisa, viewer: create(:user))).to eq("Lisa")
  end
end
