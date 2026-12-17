require "rails_helper"

RSpec.describe User do
  let(:user) { create(:user) }

  describe "#familiar_voice" do
    it "saves a comma-separated list lowercased without punctuation, and an empty one as the defaults", :aggregate_failures do
      user.set_familiar_voice(:wait, "Hold up!, one sec, ")
      expect(user.familiar_voice[:wait]).to eq(["hold up", "one sec"])

      user.set_familiar_voice(:send, "")
      expect(user.familiar_voice[:send]).to eq(User::VOICE_PHRASE_DEFAULTS[:send])
    end

    it "keeps the pause in range, and refuses a setting that doesn't exist", :aggregate_failures do
      user.set_familiar_voice(:pause_ms, 50)
      expect(user.familiar_voice[:pause_ms]).to eq(User::VOICE_PAUSE_RANGE.min)

      expect { user.set_familiar_voice(:shout, "x") }.to raise_error(ArgumentError)
    end
  end

  describe "#perceived_today" do
    # The factory user is on America/Denver.
    it "rolls the day over at 3am local", :aggregate_failures do
      {
        Time.utc(2026, 5, 15, 7, 0)  => Date.new(2026, 5, 14), # 1am MDT
        Time.utc(2026, 5, 15, 9, 0)  => Date.new(2026, 5, 15), # 3am MDT
        Time.utc(2026, 5, 15, 10, 0) => Date.new(2026, 5, 15), # 4am MDT
      }.each do |at, day|
        Timecop.freeze(at) { expect(user.perceived_today).to eq(day), at.to_s }
      end
    end
  end

  describe "the default agenda" do
    it "names one after a standard user, and puts it back on the next save if it goes", :aggregate_failures do
      expect(user.agendas.pluck(:name)).to eq([user.username])

      user.agendas.destroy_all
      user.update!(dark_mode: true)
      expect(user.agendas.pluck(:name)).to eq([user.username])
    end

    it "makes none for a guest, who has no username yet" do
      guest = create(
        :user,
        role: :guest, username: nil, email: nil, phone: nil, password: nil, password_confirmation: nil,
      )

      expect(guest.agendas).to be_empty
    end
  end

  describe "#invite!" do
    it "links the text to the list itself, so renaming the list doesn't break it" do
      list = create(:list, name: "Groceries")
      friend = create(:user, phone: "8015550100")
      allow(Rails.env).to receive(:production?).and_return(true)
      allow(SmsWorker).to receive(:perform_async)

      friend.invite!(list)
      list.update!(name: "Weekly Shop")

      expect(SmsWorker).to have_received(:perform_async).with(
        friend.phone,
        a_string_ending_with("/lists/#{list.id}"),
      )
    end
  end
end
