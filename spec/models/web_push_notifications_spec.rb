require "rails_helper"

RSpec.describe WebPushNotifications do
  let(:user) { create(:user) }

  let!(:phone) {
    UserPushSubscription.create!(
      user: user, channel: :familiar, endpoint: "https://push/phone",
      p256dh: "k", auth: "a", registered_at: 2.days.ago
    )
  }
  let!(:desk) {
    UserPushSubscription.create!(
      user: user, channel: :familiar, endpoint: "https://push/desk",
      p256dh: "k", auth: "a", registered_at: Time.current
    )
  }

  # The arguments of every push handed to WebPush. Rails.env.development?
  # short-circuits send_to with a puts, so these run as the test env.
  def pushed
    sent = []
    allow(WebPush).to receive(:payload_send) { |args| sent << args }
    yield
    sent
  end

  def send_familiar(payload, **options)
    described_class.send_to(user, payload, channel: :familiar, **options)
  end

  def subscribe(channel, endpoint)
    UserPushSubscription.create!(
      user: user, channel: channel, endpoint: endpoint,
      p256dh: "k", auth: "a", registered_at: Time.current
    )
  end

  # Every subscription is created with `userVisibleOnly: true`, which promises the
  # browser that a push results in something the person can see. WebKit enforces
  # it by revoking the SUBSCRIPTION when a worker takes a push and shows nothing,
  # so a push carrying only a count, or only a dismissal, costs that device its
  # notifications until the app is opened again.
  describe "a push with nothing to show" do
    it "never leaves for a bare count, a dismissal, or nothing at all" do
      sent = pushed {
        send_familiar({ data: { count: 0 } })
        send_familiar({ dismiss: true, tag: "familiar-1" })
        send_familiar({})
      }

      expect(sent).to be_empty
    end

    it "sends nothing from either Arcana dismiss" do
      subscribe(:whisper, "https://push/whisper")
      code = <<~ARCANA
        a = PushNotification.dismiss("tag-a")::Any
        b = Whisper.dismiss("tag-b")::Any
      ARCANA

      expect(pushed { ::Arcana.cast(user, code) }).to be_empty
    end
  end

  it "carries the count on a push that shows something, and goes out with only a body" do
    counted = pushed { send_familiar({ title: "hi", data: { count: 2 } }) }
    bodied = pushed { send_familiar({ body: "hello" }) }

    expect(counted.map { |args| JSON.parse(args[:message]).dig("data", "count") }).to eq([2, 2])
    expect(bodied.map { |args| JSON.parse(args[:message])["body"] }).to eq(["hello", "hello"])
  end

  describe "fan-out" do
    def endpoints(&block) = pushed(&block).pluck(:endpoint)

    it "reaches every registered device on the channel, unless narrowed to some", :aggregate_failures do
      subscribe(:speak, "https://push/speak")

      expect(endpoints { send_familiar({ title: "hi" }) }).to contain_exactly(
        "https://push/phone", "https://push/desk"
      )
      expect(endpoints { send_familiar({ title: "hi" }, subscriptions: [phone]) }).to eq(["https://push/phone"])
    end

    it "skips a device whose registration was revoked" do
      phone.update!(registered_at: nil)

      expect(endpoints { send_familiar({ title: "hi" }) }).to eq(["https://push/desk"])
    end

    # Sent with no `users:`, the list of everyone subscribed is a User relation
    # handed to `where`, and the query has to build.
    it "reaches every subscriber on a channel when nobody is named" do
      subscribe(:whisper, "https://push/whisper")

      sent = endpoints {
        described_class.send_to_familiar({ title: "hi" })
        described_class.send_to_whisper({ title: "Fed!" })
      }

      expect(sent).to contain_exactly("https://push/phone", "https://push/desk", "https://push/whisper")
    end

    it "counts a phone app as a subscriber only when that app hears the channel", :aggregate_failures do
      familiar_user = create(:user)
      calendar_user = create(:user)
      AppDevice.issue!(familiar_user, name: "Phone", apns_token: "cafe", features: [:push])
      AppDevice.issue!(calendar_user, name: "Phone", app: "agenda", apns_token: "beef", features: [:push])

      expect(described_class.all_whisper_subscribers).to include(familiar_user)
      expect(described_class.all_whisper_subscribers).not_to include(calendar_user)
      expect(described_class.all_familiar_subscribers).not_to include(calendar_user)
    end

    # One dead endpoint has to cost only itself.
    it "still delivers to the others when one device is gone, retiring only that one", :aggregate_failures do
      allow(SlackNotifier).to receive(:notify)
      gone = instance_double(Net::HTTPGone, body: "gone", code: "410", message: "Gone")
      sent = []
      allow(WebPush).to receive(:payload_send) { |args|
        raise WebPush::ExpiredSubscription.new(gone, "push") if args[:endpoint] == "https://push/phone"

        sent << args[:endpoint]
      }

      expect(send_familiar({ title: "hi" })).to eq("Push success")

      expect(sent).to eq(["https://push/desk"])
      expect(phone.reload.registered_at).to be_nil
      expect(phone.retired_at).to be_present
      expect(desk.reload.registered_at).to be_present
      expect(desk.retired_at).to be_nil
    end
  end

  # Every endpoint here is web.push.apple.com, where a normal-urgency push is
  # one Apple may hold until the phone next wakes on its own.
  describe "urgency" do
    # These sends are serial, so each one also needs a finite deadline or one
    # push service that never answers holds every device behind it.
    it "marks a message as high, with a finite deadline on every send" do
      sent = pushed { send_familiar({ title: "hi" }) }

      expect(sent.pluck(:urgency)).to all(eq("high"))
      expect(sent).to all(include(open_timeout: be_positive, read_timeout: be_positive))
    end

    it "keeps a timed-out device registered, since a timeout proves nothing" do
      allow(WebPush).to receive(:payload_send).and_raise(Net::ReadTimeout)

      expect { send_familiar({ title: "hi" }) }.not_to raise_error
      expect(phone.reload.registered_at).to be_present
    end

    it "goes on to the next device when one can't be reached at all", :aggregate_failures do
      [Errno::ECONNREFUSED, SocketError, OpenSSL::SSL::SSLError].each { |error|
        reached = []
        allow(WebPush).to receive(:payload_send) { |args|
          raise error if args[:endpoint] == "https://push/phone"

          reached << args[:endpoint]
        }

        expect(send_familiar({ title: "hi" })).to eq("Push success")
        expect(reached).to eq(["https://push/desk"])
        expect(phone.reload.registered_at).to be_present
      }
    end
  end
end
