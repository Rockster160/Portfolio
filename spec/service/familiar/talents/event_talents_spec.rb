require "rails_helper"

# Logging an event and moving one. A proposal is stored as JSON and run from
# there, so in practice a time is a string by the time it executes.
RSpec.describe "Familiar event talents" do
  let(:user) { create(:user) }
  let(:ctx)  { Familiar::TalentContext.new(user) }

  before { allow(ActionEventNotifier).to receive(:notify) }

  describe "log_event" do
    let(:talent) { Familiar::Talents[:log_event] }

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
    # time as when it happened.
    it "logs it when it happened, given an earlier time or the time as stored text" do
      at = 1.day.ago.change(hour: 8, min: 0, sec: 0)

      expect(log(name: "Sick", at: at).timestamp).to eq(at)
      expect(log(name: "Sick", at: (at - 1.day).iso8601).timestamp).to eq(at - 1.day)
    end

    it "stores the measurements it was given beside its own source" do
      event = log(name: "Workout", data: { "Calories" => 1394, "Duration" => 146 })

      expect(event.data).to eq("Calories" => "1394", "Duration" => "146", "source" => "familiar")
    end

    it "refuses a time that hasn't come yet", :aggregate_failures do
      [2.hours.from_now, 2.hours.from_now.iso8601].each { |at|
        expect { talent[:confirm].call({ name: "Lunch", at: at }, ctx) }.to raise_error(/hasn't happened/)
      }
    end
  end

  describe "edit_event" do
    let(:talent) { Familiar::Talents[:edit_event] }
    let!(:event) { ActionEvent.create!(user: user, name: "Sick", timestamp: Time.current) }

    it "moves it to a time given as stored text" do
      at = 2.days.ago.change(hour: 8, min: 0, sec: 0)
      payload = { id: event.id, at: at.iso8601 }
      payload.merge!(talent[:confirm].call(payload, ctx)[:resolved])

      talent[:execute].call(payload, ctx)
      expect(event.reload.timestamp).to eq(at)
    end
  end
end
