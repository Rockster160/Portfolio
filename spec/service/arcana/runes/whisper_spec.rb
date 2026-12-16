require "rails_helper"

RSpec.describe Arcana::Runes::Whisper do
  let(:deliveries) { [] }

  before {
    allow(Apns).to receive(:deliver) { |**args|
      deliveries << args
      Apns::Result.new(status: 200)
    }
  }

  def phone(user, token)
    AppDevice.issue!(
      user,
      name:             "Phone",
      apns_token:       token,
      apns_environment: "development",
      features:         ["push"],
    )
  end

  def dismissal(token)
    a_hash_including(
      token:     token,
      push_type: :background,
      payload:   hash_including(remove_tags: ["whisper-outside"]),
    )
  end

  it "takes a tagged notification off every phone with the app" do
    phone(User.me, "mine")
    phone(create(:user), "theirs")

    ::Arcana.cast(User.me, %(gone = Whisper.dismiss("whisper-outside")::Whisper))

    expect(deliveries).to contain_exactly(dismissal("mine"), dismissal("theirs"))
  end
end
