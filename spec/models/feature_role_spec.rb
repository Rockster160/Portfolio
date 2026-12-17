require "rails_helper"

RSpec.describe FeatureRole do
  let(:user) { create(:user) }

  def give(user, role)
    UserFeatureRole.create!(user: user, feature_role: role)
  end

  it "grants its flags to whoever holds it, and takes them back" do
    role = described_class.create!(name: "Testers", flags: [:invoke])
    expect(user.reload.feature?(:invoke)).to be(false)

    holding = give(user, role)
    expect(user.reload.feature?(:invoke)).to be(true)

    holding.destroy!
    expect(user.reload.feature?(:invoke)).to be(false)
  end

  it "reaches every holder when its flags change or it is deleted" do
    role = described_class.create!(name: "Testers")
    give(user, role)

    role.update!(flags: [:invoke])
    expect(user.reload.feature_flags).to eq(["invoke"])

    role.destroy!
    expect(user.reload.feature_flags).to eq([])
  end

  it "keeps a flag another held role still grants" do
    first = described_class.create!(name: "One", flags: [:invoke])
    second = described_class.create!(name: "Two", flags: [:invoke])
    give(user, first)
    give(user, second)

    first.destroy!

    expect(user.reload.feature?(:invoke)).to be(true)
  end

  it "refuses a flag that doesn't exist" do
    role = described_class.new(name: "Typo", flags: [:invokee])

    expect(role).not_to be_valid
    expect { user.feature?(:invokee) }.to raise_error(ArgumentError, /invokee/)
  end

  it "answers from the user's own row without querying" do
    role = described_class.create!(name: "Testers", flags: [:invoke])
    give(user, role)
    reloaded = User.find(user.id)

    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") {
      expect(reloaded.feature?(:invoke)).to be(true)
    }

    expect(queries).to be_empty
  end

  it "gives the admin every flag" do
    expect(create(:user, role: :admin).feature?(:invoke)).to be(true)
  end

  describe "given to guests" do
    let!(:role) { described_class.create!(name: "Guests", flags: [:invoke], given_to: :guests) }

    it "is held by a new guest, and by guests already there when it changes" do
      guest = User.create!(role: :guest)
      expect(guest.feature?(:invoke)).to be(true)

      role.update!(flags: [])
      expect(guest.reload.feature?(:invoke)).to be(false)

      role.update!(flags: [:invoke])
      expect(guest.reload.feature?(:invoke)).to be(true)
    end

    it "stops counting once the guest registers" do
      guest = User.create!(role: :guest)

      guest.update!(username: "newperson", password: "password123", password_confirmation: "password123")

      expect(guest.reload).to be_standard
      expect(guest.feature?(:invoke)).to be(false)
    end

    it "stops reaching guests when it is given to someone else" do
      guest = User.create!(role: :guest)

      role.update!(given_to: :hand_picked)

      expect(guest.reload.feature?(:invoke)).to be(false)
    end
  end

  describe "given to sign-ups" do
    let!(:role) { described_class.create!(name: "Members", flags: [:invoke], given_to: :sign_ups) }

    it "is added to a new account, and can be taken away again" do
      member = create(:user)

      expect(member.feature_roles).to eq([role])
      expect(member.reload.feature?(:invoke)).to be(true)

      UserFeatureRole.find_by!(user: member).destroy!
      expect(member.reload.feature?(:invoke)).to be(false)
    end

    it "is added when a guest finishes registering" do
      guest = User.create!(role: :guest)
      expect(guest.feature_roles).to be_empty

      guest.update!(username: "newperson", password: "password123", password_confirmation: "password123")

      expect(guest.feature_roles).to eq([role])
      expect(guest.reload.feature?(:invoke)).to be(true)
    end

    it "waits for an invited person to accept" do
      invited = User.create!(phone: "5559990001", invitation_token: "abc-def")
      expect(invited.feature_roles).to be_empty

      invited.update!(
        username:              "invitee",
        password:              "password123",
        password_confirmation: "password123",
        invitation_token:      nil,
      )

      expect(invited.feature_roles).to eq([role])
    end

    it "is never added to an existing account" do
      user
      described_class.create!(name: "Later", flags: [:invoke], given_to: :sign_ups)

      user.update!(email: "changed@example.com")

      expect(user.feature_roles.map(&:name)).to eq(["Members"])
    end
  end
end
