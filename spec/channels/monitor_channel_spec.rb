require "rails_helper"

RSpec.describe MonitorChannel, type: :channel do
  let(:user) { User.me }

  before do
    stub_connection(current_user: user)
    # Skip the `subscribed` :startup branch — we are exercising the
    # action methods, not the connect-time SHA bookkeeping.
    allow(user).to receive(:me?).and_return(false)
    allow(::Jil).to receive(:trigger)
    subscribe
  end

  # The Task listener fast-path at app/models/task.rb:307 only matches
  # `monitor::<name>` listeners when trigger_data[:channel] is present.
  # Quick-actions widgets only send `{id}`, so the channel must default
  # from id server-side or every resync/refresh/execute silently misses.
  describe "channel defaulting from id" do
    %i[execute refresh resync].each do |action|
      it "fills channel from id when #{action} action arrives without channel" do
        perform action, { "id" => "garage" }

        expect(::Jil).to have_received(:trigger).with(
          user,
          :monitor,
          hash_including(id: "garage", channel: "garage", action => true),
          hash_including(auth: :userpass)
        )
      end

      it "preserves explicit channel when #{action} action provides one" do
        perform action, { "id" => "garage", "channel" => "garage-zone-2" }

        expect(::Jil).to have_received(:trigger).with(
          user,
          :monitor,
          hash_including(id: "garage", channel: "garage-zone-2", action => true),
          hash_including(auth: :userpass)
        )
      end
    end
  end

  describe "terminal watch registration" do
    it "registers the watch and acks back to just this subscription" do
      allow(::TerminalWatch).to receive(:register).and_return("hass-sensor")

      perform :watch, { "listener" => "hass-sensor:location:doorbell", "watch_id" => "w-1" }

      expect(::TerminalWatch).to have_received(:register).with(user, "w-1", "hass-sensor:location:doorbell")
      expect(transmissions.last).to include(
        "id" => :"terminal-watch", "type" => :ack, "watch_id" => "w-1", "scope" => "hass-sensor"
      )
    end

    it "ignores a watch with no listener" do
      allow(::TerminalWatch).to receive(:register)

      perform :watch, { "watch_id" => "w-1" }

      expect(::TerminalWatch).not_to have_received(:register)
    end

    it "refreshes the lease on heartbeat" do
      allow(::TerminalWatch).to receive(:heartbeat)

      perform :watch_heartbeat, { "watch_id" => "w-1" }

      expect(::TerminalWatch).to have_received(:heartbeat).with(user, "w-1")
    end

    it "unregisters on explicit unwatch" do
      allow(::TerminalWatch).to receive(:unregister)

      perform :unwatch, { "watch_id" => "w-1" }

      expect(::TerminalWatch).to have_received(:unregister).with(user, "w-1")
    end

    it "unregisters outstanding watches when the client disconnects" do
      allow(::TerminalWatch).to receive(:register).and_return("hass-sensor")
      allow(::TerminalWatch).to receive(:unregister)
      perform :watch, { "listener" => "hass-sensor:location:doorbell", "watch_id" => "w-1" }

      unsubscribe

      expect(::TerminalWatch).to have_received(:unregister).with(user, "w-1")
    end
  end

  describe "whisper page auto-refresh on subscribe" do
    let(:eve) { FactoryBot.create(:user) }

    it "kicks a whisper-durations refresh when the client subscribes from /whisper" do
      stub_connection(current_user: eve)
      allow(::Jil).to receive(:trigger)

      subscribe(page: "/whisper")

      expect(::Jil).to have_received(:trigger).with(
        User.me,
        :monitor,
        hash_including(channel: "whisper-durations", refresh: true),
        hash_including(auth: :userpass, auth_id: eve.id)
      )
    end

    it "does not kick a whisper refresh when the page is not /whisper" do
      stub_connection(current_user: eve)
      allow(::Jil).to receive(:trigger)

      subscribe(page: "/lists")

      expect(::Jil).not_to have_received(:trigger)
    end
  end
  # A Byte window on screen holds back pushes to its own device, for as long as
  # its socket keeps answering.
  describe "presence" do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:endpoint) { "https://web.push.apple.com/desk" }
    let!(:device) {
      UserPushSubscription.create!(
        user:          user,
        channel:       :byte,
        endpoint:      endpoint,
        p256dh:        "key",
        auth:          "auth",
        registered_at: Time.current,
      )
    }
    let(:pings) { [] }

    before do
      allow(Rails).to receive(:cache).and_return(cache)
      allow(user).to receive(:me?).and_return(true)
      driver = double("driver")
      allow(driver).to receive(:ping) { |_message, &answer| pings << answer }
      allow(subscription).to receive(:socket_driver).and_return(driver)
    end

    def looking?
      cache.read(ByteNotifier.presence_key(user, device)).present?
    end

    it "counts the window as looking until it says it's hidden" do
      perform :presence, { "state" => "visible", "endpoint" => endpoint }
      expect(looking?).to be(true)

      perform :presence, { "state" => "hidden", "endpoint" => endpoint }
      expect(looking?).to be(false)
    end

    it "says nothing for a window holding no push subscription" do
      perform :presence, { "state" => "visible", "endpoint" => nil }
      perform :presence, { "state" => "visible", "endpoint" => "https://elsewhere" }

      expect(looking?).to be(false)
    end

    it "stops counting once the socket closes" do
      perform :presence, { "state" => "visible", "endpoint" => endpoint }
      unsubscribe

      expect(looking?).to be(false)
    end

    it "stays looking while pings are answered, and lapses once they aren't" do
      perform :presence, { "state" => "visible", "endpoint" => endpoint }

      travel(15.seconds) {
        pings.last.call
        subscription.send(:keep_presence)
      }
      travel(30.seconds) { expect(looking?).to be(true) }

      travel(60.seconds) {
        subscription.send(:keep_presence)
        expect(looking?).to be(false)
      }
    end
  end
end
