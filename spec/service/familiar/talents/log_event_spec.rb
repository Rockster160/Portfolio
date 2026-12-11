require "rails_helper"

RSpec.describe "log_event talent" do
  let(:user) { create(:user) }
  let(:ctx) { Familiar::TalentContext.new(user) }
  let(:talent) { Familiar::Talents[:log_event] }

  before { allow(ActionEventNotifier).to receive(:notify) }

  def log(**payload)
    talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload, ctx)
    user.action_events.last
  end

  it "logs it now when no time is given" do
    freeze_time {
      expect(log(name: "Coffee").timestamp).to eq(Time.current)
    }
  end

  # "I got sick yesterday morning": whatever listens for the event reads its
  # time as when it happened. The proposal is stored as JSON and run from
  # there, so in practice the time is a string by the time it executes.
  it "logs it when it happened, given an earlier time or the time as stored text" do
    at = 1.day.ago.change(hour: 8, min: 0, sec: 0)

    expect(log(name: "Sick", at: at).timestamp).to eq(at)
    expect(log(name: "Sick", at: (at - 1.day).iso8601).timestamp).to eq(at - 1.day)
  end

  it "stores the measurements it was given beside its own source" do
    event = log(name: "Workout", data: { "Calories" => 1394, "Duration" => 146 })

    expect(event.data).to eq("Calories" => "1394", "Duration" => "146", "source" => "familiar")
  end

  it "refuses a time that hasn't come yet" do
    expect { talent[:confirm].call({ name: "Lunch", at: 2.hours.from_now }, ctx) }.to raise_error(/hasn't happened/)
    expect { talent[:confirm].call({ name: "Lunch", at: 2.hours.from_now.iso8601 }, ctx) }.to raise_error(/hasn't happened/)
  end
end
