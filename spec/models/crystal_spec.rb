# == Schema Information
#
# Table name: crystals
#
#  id         :bigint           not null, primary key
#  user_id    :bigint
#  data       :jsonb
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  key        :string
#

RSpec.describe Crystal, type: :model do
  let!(:user) { create(:user) }
  let(:crystals) { user.crystals }

  it "gets, sets and dig-sets nested values that survive a reload", :aggregate_failures do
    expect(crystals.get(:bowlingCarStarted)).to eq({})

    crystals.set(:blah, { thing: :set })
    expect(crystals.get(:blah)).to match_hash({ thing: "set" })

    crystals.dig_set(:car, :state, :on)
    expect(crystals.get(:car)).to match_hash({ state: "on" })
    expect(crystals.dig(:car, :state)).to eq("on")

    crystals.dig_set(:oauth, :tesla, :access_token, "blah access blah")
    crystals.dig_set(:oauth, :tesla, :refresh_token, "blahrefreshblah")
    expect(crystals.reload.dig(:oauth, :tesla, :access_token)).to eq("blah access blah")
    expect(crystals.reload.dig(:oauth, :tesla, :refresh_token)).to eq("blahrefreshblah")
  end

  describe "(user_id, key) uniqueness" do
    it "rejects a second row with the same (user_id, key) at the DB level" do
      crystals.create!(key: "DupeKey", data: { a: 1 })
      expect {
        crystals.create!(key: "DupeKey", data: { a: 2 })
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "by(key) does not race-create a duplicate" do
      crystals.by(:WinAtRace)
      expect {
        crystals.by(:WinAtRace)
      }.not_to change { crystals.where(key: "WinAtRace").count }.from(1)
    end
  end
end
