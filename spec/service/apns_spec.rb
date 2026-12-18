require "rails_helper"

RSpec.describe Apns do
  let(:production_key) { OpenSSL::PKey::EC.generate("prime256v1") }
  let(:sandbox_key) { OpenSSL::PKey::EC.generate("prime256v1") }
  let(:env) {
    {
      "PORTFOLIO_APNS_KEY"            => production_key.to_pem.gsub("\n", "\\n"),
      "PORTFOLIO_APNS_KEY_ID"         => "PRODKEY123",
      "PORTFOLIO_APNS_SANDBOX_KEY"    => sandbox_key.to_pem,
      "PORTFOLIO_APNS_SANDBOX_KEY_ID" => "SANDKEY123",
      "PORTFOLIO_APNS_TEAM_ID"        => "TEAM123456",
    }
  }

  before do
    described_class.instance_variable_set(:@provider_tokens, nil)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:fetch).and_call_original
    env.each { |name, value|
      allow(ENV).to receive(:[]).with(name).and_return(value)
      allow(ENV).to receive(:fetch).with(name, anything).and_return(value)
    }
  end

  after { described_class.instance_variable_set(:@provider_tokens, nil) }

  def signed_with(token, key)
    JWT.decode(token, key, true, algorithm: "ES256")
  rescue JWT::VerificationError
    nil
  end

  it "signs each environment's pushes with that environment's key", :aggregate_failures do
    production = described_class.send(:provider_token, :production)
    sandbox = described_class.send(:provider_token, :development)

    expect(signed_with(production, production_key)&.last).to include("kid" => "PRODKEY123")
    expect(signed_with(sandbox, sandbox_key)&.last).to include("kid" => "SANDKEY123")
    expect(signed_with(sandbox, production_key)).to be_nil
  end

  it "signs sandbox pushes with the production key when there is no sandbox key" do
    env.merge!("PORTFOLIO_APNS_SANDBOX_KEY" => nil, "PORTFOLIO_APNS_SANDBOX_KEY_ID" => nil)
    env.each { |name, value|
      allow(ENV).to receive(:[]).with(name).and_return(value)
      allow(ENV).to receive(:fetch).with(name, anything).and_return(value)
    }

    sandbox = described_class.send(:provider_token, :development)

    expect(signed_with(sandbox, production_key)&.last).to include("kid" => "PRODKEY123")
  end

  # A push with no key to sign it never reached Apple, so it isn't reported as sent.
  it "reports a push it has no key for as not sent, and logs why", :aggregate_failures do
    allow(Rails.env).to receive(:local?).and_return(false)
    allow(described_class).to receive(:call)
    allow(ENV).to receive(:fetch).with("PORTFOLIO_APNS_TEAM_ID", anything).and_return(nil)
    allow(Rails.logger).to receive(:warn)

    result = described_class.deliver(token: "cafe", payload: { aps: {} }, push_type: :background)

    expect(result).not_to be_ok
    expect(result.reason).to eq(:NotConfigured)
    expect(described_class).not_to have_received(:call)
    expect(Rails.logger).to have_received(:warn).with(
      "[APNS] background push to production not sent: 0 NotConfigured",
    )
  end

  # Apple refuses a push whose topic isn't the bundle id of the app the token
  # belongs to, so a Lists phone sent Familiar's topic would never hear anything.
  it "sends each app's pushes under that app's own topic", :aggregate_failures do
    topics = []
    ["PORTFOLIO_APNS_TOPIC", "PORTFOLIO_APNS_LISTS_TOPIC", "PORTFOLIO_APNS_CALENDAR_TOPIC"].each { |name|
      allow(ENV).to receive(:fetch).with(name, anything) { |_name, default| default }
    }
    allow(Rails.env).to receive(:local?).and_return(false)
    allow(described_class).to receive(:call) { |_env, _path, headers, _body|
      topics << headers["apns-topic"]
      Apns::Result.new(status: 200)
    }

    described_class.deliver(token: "cafe", payload: { aps: {} })
    described_class.deliver(token: "cafe", payload: { aps: {} }, app: :lists)
    described_class.deliver(token: "cafe", payload: { aps: {} }, app: :calendar)
    described_class.deliver(
      token:        "cafe",
      payload:      { aps: {} },
      push_type:    :widgets,
      topic_suffix: "push-type.widgets",
      app:          :lists,
    )

    expect(topics).to eq([
      "com.ardesian.arcana-familiar",
      "com.ardesian.lists",
      "com.ardesian.calendar",
      "com.ardesian.lists.push-type.widgets",
    ])
    expect(described_class.topics).to eq(["com.ardesian.arcana-familiar", "com.ardesian.lists", "com.ardesian.calendar"])
  end

  describe "how long Apple keeps trying an unreachable phone" do
    def expiration_for(push_type, **options)
      captured = nil
      allow(Rails.env).to receive(:local?).and_return(false)
      allow(described_class).to receive(:call) { |_env, _path, headers, _body|
        captured = headers["apns-expiration"].to_i
        Apns::Result.new(status: 200)
      }
      described_class.deliver(token: "cafe", payload: { aps: {} }, push_type: push_type, **options)
      captured
    end

    it "keeps an alert for a day and never stores a silent push", :aggregate_failures do
      freeze_time {
        expect(expiration_for(:alert)).to eq(1.day.from_now.to_i)
        expect(expiration_for(:liveactivity)).to eq(1.hour.from_now.to_i)
        expect(expiration_for(:background)).to eq(0)
        expect(expiration_for(:alert, expiration: 0)).to eq(0)
      }
    end
  end
end
