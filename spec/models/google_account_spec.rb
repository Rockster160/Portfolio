# == Schema Information
#
# Table name: google_accounts
#
#  id                  :bigint           not null, primary key
#  user_id             :bigint           not null
#  email               :string           not null
#  access_token        :text
#  refresh_token       :text
#  id_token            :text
#  tokens_refreshed_at :datetime
#  reauth_required_at  :datetime
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  disconnected_at     :datetime
#

require "rails_helper"

RSpec.describe GoogleAccount do
  let(:user) { create(:user) }

  it "leaves the account's own email alone when a Google account is connected", :aggregate_failures do
    user.update!(email: nil)
    described_class.create!(user: user, email: "mine@example.com")
    expect(user.reload.email).to be_nil

    user.update!(email: "own@example.com")
    described_class.create!(user: user, email: "second@example.com")
    expect(user.reload.email).to eq("own@example.com")
  end

  describe "validations" do
    it "requires email" do
      account = described_class.new(user: user)
      expect(account).not_to be_valid
      expect(account.errors[:email]).to be_present
    end

    it "enforces unique email per user" do
      described_class.create!(user: user, email: "alice@example.com")
      dup = described_class.new(user: user, email: "alice@example.com")
      expect(dup).not_to be_valid
    end

    it "lets different users share an email" do
      other = create(:user, phone: "5550000999")
      described_class.create!(user: user, email: "alice@example.com")
      expect(described_class.new(user: other, email: "alice@example.com")).to be_valid
    end

    it "normalizes the email to lowercase + trimmed" do
      account = described_class.create!(user: user, email: " ALICE@example.COM ")
      expect(account.email).to eq("alice@example.com")
    end
  end

  describe "associations" do
    it "destroys its agendas when destroyed (cascades sync data)" do
      account = described_class.create!(user: user, email: "alice@example.com")
      account.agendas.create!(user: user, source: :google, external_id: "cal-1", name: "Personal")
      expect { account.destroy }.to change(Agenda, :count).by(-1)
    end
  end

  describe "reauth helpers" do
    let(:account) { described_class.create!(user: user, email: "alice@example.com") }

    it "flips on mark_reauth_required! and back on clear_reauth_required!", :aggregate_failures do
      expect(account).not_to be_needs_reauth

      account.mark_reauth_required!
      expect(account).to be_needs_reauth
      expect(account.reauth_required_at).to be_present

      account.clear_reauth_required!
      expect(account.reauth_required_at).to be_nil
      expect(account).not_to be_needs_reauth
    end
  end
end
