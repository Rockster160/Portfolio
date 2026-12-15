# == Schema Information
#
# Table name: ciphers
#
#  id         :bigint           not null, primary key
#  user_id    :bigint           not null
#  name       :text             not null
#  value      :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#

require "rails_helper"

RSpec.describe Cipher do
  let(:user) { create(:user) }

  it "stores the value encrypted, never as written" do
    cipher = user.ciphers.create!(name: "OpenAI", value: "sk-user-own-1234")
    raw = described_class.connection.select_value("SELECT value FROM ciphers WHERE id = #{cipher.id}")

    expect(raw).not_to include("sk-user-own")
    expect(cipher.reload.value).to eq("sk-user-own-1234")
    expect(cipher.hint).to eq("…1234")
  end

  it "is found by name in any case, and one name holds one value" do
    user.ciphers.create!(name: "OpenAI", value: "a")

    expect(user.ciphers.named(" openai ").value).to eq("a")
    expect(user.ciphers.new(name: "OPENAI", value: "b")).not_to be_valid
    expect(create(:user).ciphers.new(name: "OpenAI", value: "b")).to be_valid
  end
end
