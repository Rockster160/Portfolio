require "rails_helper"

RSpec.describe WebhooksController, type: :controller do
  describe "POST #google_calendar" do
    let!(:agenda) {
      create(
        :agenda,
        source:            :google,
        external_id:       "cal-1",
        watch_channel_id:  "ch-abc",
        watch_resource_id: "res-abc",
        watch_expires_at:  1.day.from_now,
      )
    }

    before { allow(GoogleCalendarSyncWorker).to receive(:perform_async) }

    def deliver(channel: "ch-abc", token: nil, state: "exists")
      request.headers["X-Goog-Channel-Id"] = channel
      request.headers["X-Goog-Channel-Token"] = token || GoogleCalendar::WatchManager.token_for(agenda)
      request.headers["X-Goog-Resource-State"] = state
      post :google_calendar
    end

    it "enqueues a sync when the headers identify a known channel + matching token" do
      deliver

      expect(response).to have_http_status(:no_content)
      expect(GoogleCalendarSyncWorker).to have_received(:perform_async).with(agenda.id, "webhook")
    end

    it "ignores the initial sync handshake and unknown channel ids" do
      deliver(state: "sync")
      expect(response).to have_http_status(:no_content)

      deliver(channel: "nope")
      expect(response).to have_http_status(:no_content)

      expect(GoogleCalendarSyncWorker).not_to have_received(:perform_async)
    end

    it "rejects deliveries with a wrong token" do
      deliver(token: "forged")

      expect(response).to have_http_status(:forbidden)
      expect(GoogleCalendarSyncWorker).not_to have_received(:perform_async)
    end
  end

  # The relay on the home Mac posts here every couple of minutes, which makes "is that machine
  # alive?" answerable from prod: a sleeping Mac and a mis-forwarded router both look like a dead
  # port to the network walk.
  describe "POST #proxy_heartbeat" do
    let(:user) { User.me }
    let(:proxy_down) { false }

    before do
      DataStorage.where(
        name: [ProxyRequest::RELAY_SEEN_AT_KEY, ProxyRequest::RELAY_LAN_KEY],
      ).delete_all
      allow(TeslaProxyRecoveryWorker).to receive(:perform_async)
      allow(controller).to receive(:current_user).and_return(user)
      allow(DataStorage).to receive(:[]).and_call_original
      allow(DataStorage).to receive(:[]).with(:tesla_proxy_unreachable).and_return(proxy_down)
    end

    # A hung NIC moves the Mac to a different address while the relay keeps checking in, and
    # prod has no other way to learn it.
    it "stamps the check-in and the LAN address the relay reports, leaving a healthy proxy be" do
      post :proxy_heartbeat, params: { lan_ip: "192.168.0.160", interface: "en7" }

      expect(response).to have_http_status(:ok)
      expect(ProxyRequest.relay_last_seen_at).to be_within(5.seconds).of(Time.current)
      expect(ProxyRequest.relay_lan).to include(ip: "192.168.0.160", interface: "en7")
      expect(TeslaProxyRecoveryWorker).not_to have_received(:perform_async)
    end

    context "when prod still believes the proxy is down" do
      let(:proxy_down) { true }

      it "kicks off recovery, since the check-in is the moment prod learns the Mac is back" do
        post :proxy_heartbeat

        expect(TeslaProxyRecoveryWorker).to have_received(:perform_async)
      end
    end

    # Loud rather than a quiet :ok: a relay that believes it is checking in while prod records
    # nothing is the blind spot this endpoint exists to close.
    context "when the caller isn't the owner" do
      let(:user) { nil }

      it "401s and records nothing" do
        post :proxy_heartbeat

        expect(response).to have_http_status(:unauthorized)
        expect(ProxyRequest.relay_last_seen_at).to be_nil
      end
    end
  end
end
