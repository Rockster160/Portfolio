require "rails_helper"

RSpec.describe LocatePing do
  let(:owner) { User.me }
  let(:household) { ChoreHousehold.find_by(id: owner.chore_household_id) || create(:chore_household, owner_user: owner) }
  let(:partner) {
    create(:user).tap { |user|
      create(:chore_household_membership, chore_household: household, user: user)
      owner.reload
      user.reload
    }
  }
  let(:sent) { [] }
  let(:status) { 200 }

  before do
    allow(Apns).to receive(:deliver) { |**args|
      sent << args
      Apns::Result.new(status: status)
    }
  end

  def device!(user, token, platform: :ios, permissions: { push: :granted }, **)
    AppDevice.issue!(user, name: token, apns_token: token, platform: platform, permissions: permissions, **).first
  end

  describe ".send!" do
    it "sounds the phone with one push that also wakes the app", :aggregate_failures do
      device!(owner, "phone")
      device!(owner, "ipad", platform: :ipados)
      device!(owner, "lists", app: :lists)

      described_class.send!(from: owner, to: owner)

      expect(sent.sole).to include(token: "phone", push_type: :alert)
      expect(sent.sole[:payload]).to include(tag: "locate-ping", locate_ping: "Here's your phone")
      expect(sent.sole[:payload][:aps]).to include(
        sound:                "locate_ping.caf",
        "content-available":  1,
        "interruption-level": "time-sensitive",
      )
      expect(sent.sole[:expiration]).to be_within(5.seconds).of(2.minutes.from_now)
    end

    it "names who is pinging on somebody else's phone" do
      device!(partner, "theirs")

      described_class.send!(from: owner, to: partner)

      expect(sent.sole[:payload][:locate_ping]).to eq("#{owner.first_name} is pinging your phone")
    end

    it "rings a device whose notifications are switched off in its settings but allowed by it" do
      device!(owner, "mac", platform: :macos, features: [])

      described_class.send!(from: owner, to: owner, kind: :mac)

      expect(sent.sole[:token]).to eq("mac")
    end

    it "says so when there's no such device, or it isn't allowed to make a sound", :aggregate_failures do
      device!(owner, "ipad", platform: :ipados, permissions: {})

      expect { described_class.send!(from: owner, to: owner) }.to raise_error(described_class::Refused, /isn't signed in/)
      expect {
        described_class.send!(from: owner, to: owner, kind: :ipad)
      }.to raise_error(described_class::Refused, /aren't allowed/)
      expect(sent).to be_empty
    end

    context "when Apple refuses it" do
      let(:status) { 500 }

      it "doesn't claim it rang" do
        device!(owner, "phone")

        expect { described_class.send!(from: owner, to: owner) }.to raise_error(described_class::Refused)
      end
    end
  end

  it "has its sound in the app" do
    expect(Rails.root.join("ios/familiar/App/Resources/Sounds/#{described_class::SOUND}.caf")).to exist
  end

  describe "the ping_device talent" do
    let(:talent) { Familiar::Talents[:ping_device] }

    def run(user, payload)
      ctx = Familiar::TalentContext.new(user, conversation: Conversation.create!(user: user, familiar_theme: :byte))
      confirm = talent[:confirm].call(payload, ctx)
      result = talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
      talent[:receipt].call(result, ctx)
    end

    it "pings their own phone when nothing else is named" do
      device!(owner, "phone")

      expect(run(owner, {})).to eq("Pinged your phone 🔔")
    end

    it "pings each way between two people in a household", :aggregate_failures do
      device!(partner, "theirs")
      device!(owner, "mine")

      expect(run(owner, { who: partner.first_name })).to eq("Pinged #{partner.first_name}'s phone 🔔")
      run(partner, { who: owner.first_name })
      expect(sent.pluck(:token)).to eq(["theirs", "mine"])
    end

    it "refuses a watch, a stranger, and a person without messages to others", :aggregate_failures do
      device!(owner, "phone")
      device!(partner, "theirs")

      expect { run(owner, { device: "watch" }) }.to raise_error(/not a watch/)
      expect { run(owner, { who: "Nobody" }) }.to raise_error(/not sure who/)
      partner.update!(familiar_features: [])
      expect { run(partner, { who: owner.first_name }) }.to raise_error(/isn't switched on/)
      expect(sent).to be_empty
    end
  end
end
