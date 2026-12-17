require "rails_helper"

RSpec.describe DeviceLoginToken do
  let(:user) { create(:user) }

  describe ".issue!" do
    it "mints a token, a numeric code, and an expiry" do
      token = described_class.issue!(user)

      expect(token.plain_token.length).to be >= 32
      expect(token.plain_code).to match(/\A\d{6}\z/)
      expect(token.expires_at).to be_within(5.seconds).of(described_class::TTL.from_now)
      expect(token).to be_live
    end

    it "keeps neither the link nor the code in the table, so reading it signs no one in" do
      token = described_class.issue!(user)
      stored = described_class.find(token.id)

      expect([stored.token, stored.code]).not_to include(token.plain_token, token.plain_code)
      expect(described_class.claim_token(stored.token)).to be_nil
      expect(described_class.claim_code(user, stored.code)).to be_nil
      expect(described_class.claim_token(token.plain_token)).to eq(user)
    end

    it "retires the user's previous token" do
      old = described_class.issue!(user)
      described_class.issue!(user)

      expect(described_class.exists?(old.id)).to be(false)
      expect(described_class.where(user: user).count).to eq(1)
    end

    it "leaves other users' tokens alone" do
      other = described_class.issue!(create(:user))
      described_class.issue!(user)

      expect(described_class.exists?(other.id)).to be(true)
    end
  end

  describe ".issue_for!" do
    let(:owner) { create(:user) }
    let!(:chelsea) { create(:user, username: "Alchemibluum") }

    before { allow(User).to receive(:me).and_return(owner) }

    def signs_in(who)
      described_class.claim_token(described_class.issue_for!(who).plain_token)
    end

    it "is for the owner when no one is named" do
      expect(signs_in(nil)).to eq(owner)
      expect(signs_in("")).to eq(owner)
    end

    it "takes a user id" do
      expect(signs_in(chelsea.id.to_s)).to eq(chelsea)
    end

    it "takes a username, whatever the case typed" do
      expect(signs_in("alchemibluum")).to eq(chelsea)
    end

    it "takes the name or a nickname the owner has for them in their contacts" do
      Contact.create!(user: owner, name: "Chelsea", nickname: "Chels, Babe", friend: chelsea)

      expect(signs_in("chelsea")).to eq(chelsea)
      expect(signs_in("babe")).to eq(chelsea)
    end

    it "skips a contact by that name who has no account" do
      Contact.create!(user: owner, name: "Chelsea")

      expect { described_class.issue_for!("chelsea") }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises for a name nobody has, minting nothing" do
      expect { described_class.issue_for!("nobody-here") }.to raise_error(ActiveRecord::RecordNotFound)
      expect(described_class.count).to eq(0)
    end
  end

  describe ".claim_token" do
    it "returns the user and burns the token" do
      token = described_class.issue!(user)

      expect(described_class.claim_token(token.plain_token)).to eq(user)
      expect(token.reload).to be_used
    end

    it "refuses a second use, and an expired token" do
      token = described_class.issue!(user)
      described_class.claim_token(token.plain_token)
      expect(described_class.claim_token(token.plain_token)).to be_nil

      expired = described_class.issue!(create(:user))
      expired.update!(expires_at: 1.second.ago)
      expect(described_class.claim_token(expired.plain_token)).to be_nil
    end

    it "signs in only one of two requests racing with the same link" do
      token = described_class.issue!(user)
      first = described_class.find(token.id)
      second = described_class.find(token.id)

      expect(first.consume!).to be(true)
      expect(second.consume!).to be(false)
    end

    it "refuses a blank or unknown token" do
      expect(described_class.claim_token(nil)).to be_nil
      expect(described_class.claim_token("")).to be_nil
      expect(described_class.claim_token("nope")).to be_nil
    end
  end

  describe ".claim_code" do
    it "returns the user and burns the token" do
      token = described_class.issue!(user)

      expect(described_class.claim_code(user, token.plain_code)).to eq(user)
      expect(token.reload).to be_used
    end

    it "accepts the code with the display spacing typed in" do
      token = described_class.issue!(user)

      expect(described_class.claim_code(user, token.formatted_code)).to eq(user)
    end

    it "refuses a second use, and an expired code" do
      token = described_class.issue!(user)
      described_class.claim_code(user, token.plain_code)
      expect(described_class.claim_code(user, token.plain_code)).to be_nil

      other = create(:user)
      expired = described_class.issue!(other)
      expired.update!(expires_at: 1.second.ago)
      expect(described_class.claim_code(other, expired.plain_code)).to be_nil
    end

    it "refuses another user's code" do
      token = described_class.issue!(user)
      stranger = create(:user)

      expect(described_class.claim_code(stranger, token.plain_code)).to be_nil
      expect(token.reload).not_to be_used
    end

    it "counts wrong guesses and stops accepting the real code once the budget is spent" do
      token = described_class.issue!(user)
      wrong = format("%06d", (token.plain_code.to_i + 1) % 1_000_000)

      described_class::MAX_ATTEMPTS.times { described_class.claim_code(user, wrong) }

      expect(token.reload.attempts).to eq(described_class::MAX_ATTEMPTS)
      expect(described_class.claim_code(user, token.plain_code)).to be_nil
    end

    it "refuses the right code once parallel guesses have spent the attempts it was checked against" do
      token = described_class.issue!(user)
      described_class.where(id: token.id).update_all(attempts: described_class::MAX_ATTEMPTS) # rubocop:disable Rails/SkipsModelValidations
      # The live check has already passed for this guess; the others landed after it.
      allow(described_class).to receive(:live).and_return(described_class.where(id: token.id))

      expect(described_class.claim_code(user, token.plain_code)).to be_nil
      expect(token.reload).not_to be_used
    end

    it "ignores anything that is not a six digit code without spending an attempt" do
      token = described_class.issue!(user)

      expect(described_class.claim_code(user, "password123")).to be_nil
      expect(described_class.claim_code(user, "12345")).to be_nil
      expect(token.reload.attempts).to eq(0)
    end
  end

  describe "#formatted_code" do
    it "splits the code into two groups of three" do
      allow(SecureRandom).to receive(:random_number).and_return(483_912)

      expect(described_class.issue!(user).formatted_code).to eq("483 912")
    end
  end
end
