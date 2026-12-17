require "rails_helper"

# Timers started and tapped on a wall screen, which queues its taps while it has
# no connection and sends them later, each saying when it happened.
RSpec.describe "Familiar timers from a wall screen", type: :request do
  let(:user) { User.me }
  let!(:housemate) { create(:user, chore_household_id: user.chore_household_id) }

  def sign_in(account=user)
    host! "familiar.example.com"
    super
  end

  before do
    sign_in
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  around { |example| Sidekiq::Testing.fake! { example.run } }

  def start(**params)
    post "/familiar/timers", params: { seconds: 600, name: "Pasta", **params }, as: :json
    response.body.present? ? response.parsed_body : {}
  end

  describe "POST /familiar/timers" do
    it "answers a repeated start with the timer the first one made" do
      first = start(client_id: "tap-1")
      again = start(client_id: "tap-1")

      expect(again["id"]).to eq(first["id"])
      expect(user.timers.where(name: "Pasta").count).to eq(1)
    end

    it "ends a start that arrives late when it would have ended had it arrived on time" do
      pressed = 4.minutes.ago.change(usec: 0)

      timer = Timer.find(start(started_at: pressed.iso8601)["id"])

      expect(timer.end_at).to eq(pressed + 10.minutes)
    end

    it "starts one for a housemate, and refuses anyone outside the household", :aggregate_failures do
      theirs = start(for_user_id: housemate.id)
      expect(Timer.find(theirs["id"]).user).to eq(housemate)

      stranger = create(:user, chore_household_id: nil)
      start(for_user_id: stranger.id)
      expect(response).to have_http_status(:forbidden)
    end

    it "lets whoever started a housemate's timer pause it" do
      theirs = start(for_user_id: housemate.id)

      post "/familiar/timers/#{theirs["id"]}/pause", as: :json

      expect(response).to have_http_status(:ok)
      expect(Timer.find(theirs["id"]).paused_at).to be_present
    end

    it "carries the screen acting for it, its temperature and what it ends with" do
      json = start(device: "kitchen-tablet", temperature: "400°F")

      expect(json).to include("acting_device" => "kitchen-tablet", "temperature" => "400°F", "end_actions" => [])
    end
  end

  describe "a tap sent late" do
    let!(:timer) { Timer.find(start(started_at: 5.minutes.ago.iso8601)["id"]) }

    it "pauses with what was left when it was tapped, once however often it's sent", :aggregate_failures do
      tapped = { at: 2.minutes.ago.iso8601, elapsed_ms: 1, boot_id: "b", trusted: true }
      body = { client_mutation_id: "pause-1", client_pressed_at: tapped }

      post "/familiar/timers/#{timer.id}/pause", params: body, as: :json
      expect(timer.reload.paused_remaining_ms).to be_within(2_000).of(7.minutes.in_milliseconds)

      post "/familiar/timers/#{timer.id}/resume", params: { client_mutation_id: "resume-1" }, as: :json
      post "/familiar/timers/#{timer.id}/pause", params: body, as: :json
      expect(timer.reload.paused_at).to be_nil
    end
  end

  # The screen that started it saw it end with no connection and reports it.
  describe "POST /familiar/timers/:id/ended" do
    let!(:timer) {
      Timer.find(start(device: "kitchen-tablet")["id"]).tap { |t|
        t.update!(callbacks: [{ id: "p", when: { type: "complete" }, then: { type: "push" } }])
      }
    }

    before { allow(WebPushNotifications).to receive(:send_to) }

    it "runs what it ends with once, so the server's own fire after it does nothing", :aggregate_failures do
      travel_to(timer.end_at + 30.seconds) do
        post "/familiar/timers/#{timer.id}/ended", params: { end_at: timer.end_at.iso8601 }, as: :json
        expect(response.parsed_body["ran"]).to be(true)
        expect(WebPushNotifications).to have_received(:send_to).with(user, hash_including(title: "Pasta"), anything)

        # The fire was already queued for the same end; it finds the end claimed.
        timer.reload.update_columns(fired_at: nil)
        expect { TimerFireWorker.new.perform(timer.id) }.not_to change(Message, :count)
      end

      expect(WebPushNotifications).to have_received(:send_to).with(user, hash_including(title: "Pasta"), anything).once
    end

    it "does nothing for an end the timer has since moved past" do
      post "/familiar/timers/#{timer.id}/ended", params: { end_at: 1.hour.ago.iso8601 }, as: :json

      expect(response.parsed_body["ran"]).to be(false)
      expect(WebPushNotifications).not_to have_received(:send_to)
    end
  end
end
