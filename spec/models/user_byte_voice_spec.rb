require "rails_helper"

RSpec.describe User, "#byte_voice" do
  let(:user) { User.me }

  it "goes back to the defaults when a list is saved empty" do
    user.set_byte_voice(:send, "")

    expect(user.byte_voice[:send]).to eq(User::VOICE_PHRASE_DEFAULTS[:send])
  end

  it "saves a comma-separated list, lowercased and without punctuation" do
    user.set_byte_voice(:wait, "Hold up!, one sec, ")

    expect(user.byte_voice[:wait]).to eq(["hold up", "one sec"])
  end

  it "keeps the pause in range" do
    user.set_byte_voice(:pause_ms, 50)

    expect(user.byte_voice[:pause_ms]).to eq(User::VOICE_PAUSE_RANGE.min)
  end

  it "refuses a setting that doesn't exist" do
    expect { user.set_byte_voice(:shout, "x") }.to raise_error(ArgumentError)
  end
end
