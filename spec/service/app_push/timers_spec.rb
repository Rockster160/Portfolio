require "rails_helper"

RSpec.describe AppPush::Timers do
  let(:user) { User.me }
  let(:device) {
    AppDevice.issue!(
      user,
      name:                 "Phone",
      apns_token:           "abc",
      push_to_start_tokens: { "timer" => "start-token" },
      features:             ["live_activities"],
    ).first
  }
  let(:timer) { Familiar::Timers.create!(user: user, seconds: 300, label: "Pasta") }
  let(:sent) { [] }

  # Read fresh each time, since a test sends more between its checks.
  def activity_pushes = sent.select { |push| push[:push_type] == :liveactivity }

  around { |example| Sidekiq::Testing.fake! { example.run } }

  before do
    device
    allow(AppTimerPushWorker).to receive(:perform_async)
    allow(Apns).to receive(:deliver) { |**args|
      sent << args
      Apns::Result.new(status: 200)
    }
  end

  it "starts a Live Activity once, however many times the timer is announced", :aggregate_failures do
    described_class.sync(timer, :created)
    described_class.sync(timer, :started)

    expect(activity_pushes.length).to eq(1)
    start = activity_pushes.first
    expect(start).to include(token: "start-token", push_type: :liveactivity, topic_suffix: "push-type.liveactivity")
    expect(start[:payload][:aps]).to include(
      event:             "start",
      "attributes-type": "TimerActivityAttributes",
      attributes:        hash_including(timer_id: timer.id, name: "Pasta"),
      "content-state":   hash_including(state: "running", ends_at: timer.end_at.to_f),
      "relevance-score": 10_000_000_000 - timer.end_at.to_f,
    )
  end

  it "updates the registered activity on pause and ends it when the timer goes", :aggregate_failures do
    AppLiveActivity.create!(app_device: device, activity_id: "A1", kind: :timer, ref_id: timer.id.to_s, push_token: "live-1")

    timer.pause!
    described_class.sync(timer, :paused)
    expect(activity_pushes.last).to include(token: "live-1")
    expect(activity_pushes.last[:payload][:aps]).to include(
      event:             "update",
      "content-state":   hash_including(state: "paused"),
      "relevance-score": 1,
    )

    Familiar::Timers.stop!(timer)
    described_class.sync(timer, :archived)
    expect(activity_pushes.last[:payload][:aps]).to include(event: "end")
    expect(AppLiveActivity.find_by(activity_id: "A1").ended_at).to be_present
  end

  it "wakes a phone showing timers with the timer, to pass on to its watch", :aggregate_failures do
    described_class.sync(timer, :started)
    described_class.gone(timer.id, user.id)

    woken = sent.select { |push| push[:push_type] == :background }
    expect(woken.pluck(:token)).to eq(["abc", "abc"])
    expect(woken.first[:payload][:timer]).to include(id: timer.id, state: :running)
    expect(woken.last[:payload]).to include(timers_changed: true)
    expect(sent.select { |push| push[:payload][:cancel_timer] }).to be_empty
  end

  describe "a timer cancelled before it rings" do
    let(:ringing) {
      AppDevice.issue!(
        user,
        name:        "Alarm phone",
        apns_token:  "ring",
        features:    ["alarms"],
        preferences: { alarms_ring_timers: true },
      ).first
    }
    let(:notes) { sent.select { |push| push[:payload][:cancel_timer] } }

    before { ringing }

    it "tells a phone that rings timers with a quiet note that cancels it", :aggregate_failures do
      Familiar::Timers.stop!(timer)
      described_class.sync(timer, :archived)

      expect(notes.length).to eq(1)
      expect(notes.first).to include(token: "ring", push_type: :alert, expiration: timer.end_at)
      expect(notes.first[:payload]).to include(cancel_timer: timer.id)
      expect(notes.first[:payload][:aps]).to include(
        alert:                { title: "Pasta", body: "Cancelled" },
        "mutable-content":    1,
        "interruption-level": :passive,
      )
    end

    it "says nothing once it has rung, or to a phone not ringing timers", :aggregate_failures do
      travel_to(timer.end_at + 1.minute) {
        Familiar::Timers.stop!(timer)
        described_class.sync(timer, :archived)
      }
      expect(notes).to be_empty

      ringing.update!(preferences: { alarms_ring_timers: false })
      other = Familiar::Timers.create!(user: user, seconds: 300, label: "Tea")
      Familiar::Timers.stop!(other)
      described_class.sync(other, :archived)
      expect(notes).to be_empty
    end

    it "tells it when the timer is deleted instead" do
      described_class.gone(timer.id, user.id, "Pasta", timer.end_at.iso8601)

      expect(notes.first[:payload][:aps][:alert]).to eq(title: "Pasta", body: "Cancelled")
    end
  end

  it "leaves the Live Activity alone on a device that turned them off for timers" do
    device.update!(preferences: { live_activities_for_timers: false })
    described_class.sync(timer, :created)

    expect(activity_pushes).to be_empty
  end
end
