require "rails_helper"

RSpec.describe Familiar::WorkoutPlans do
  include ActiveSupport::Testing::TimeHelpers

  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:ctx)   { Familiar::TalentContext.new(user, conversation: convo) }
  let(:board) {
    user.quest_boards.create!(name: "30-day calisthenics", kind: :trainer, data: {
      updatedAt: 5,
      workouts:  [
        { id: "a", name: "Full-body calisthenics", minutes: 20, exercises: [] },
        { id: "rest", name: "Rest", log: false, exercises: [] },
      ],
      sessions:  [],
      plan:      {
        sections: [{ id: "p1", name: "Week 1", days: [
          { id: "d1", workout: "a" }, { id: "d2", workout: "rest" }, { id: "d3", workout: "a" }
        ] }],
        done:     {},
      },
    }.deep_stringify_keys)
  }

  before {
    board
    allow(Familiar::ActivityChip).to receive(:broadcast)
    allow(ActionEventNotifier).to receive(:notify)
    allow(MonitorChannel).to receive(:broadcast_to)
  }

  def run(name, payload={})
    talent = Familiar::Talents[name]
    talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
  end

  def done
    board.reload.data.dig("plan", "done")
  end

  describe "show_workout_plan" do
    it "puts the live board in the thread and says which day is next" do
      result = run(:show_workout_plan)

      expect(convo.messages.last.metadata["workout_plan"]).to eq("board_id" => board.id)
      expect(result).to include(days_done: 0, days_total: 3, next_day: "Day 1 (Week 1): Full-body calisthenics")
    end

    it "finds nobody else's plan" do
      other = Familiar::TalentContext.new(create(:user), conversation: convo)

      expect {
        Familiar::Talents[:show_workout_plan][:confirm].call({}, other)
      }.to raise_error(/no workout plan yet/)
    end
  end

  describe "mark_workout_day" do
    it "ticks the day the plan is on and logs its workout" do
      result = run(:mark_workout_day)

      expect(done["d1"]).to include("level" => "full")
      expect(board.data["updatedAt"]).to be > 5
      event = user.action_events.find(result[:action_event_id])
      expect(event).to have_attributes(name: "Workout", notes: "Full-body calisthenics")
      expect(event.data).to include("Duration" => 20, "source" => "trainer")
      hook = board.data["sessions"].first["finishes"].first["hooks"].first
      expect(hook).to include("eventId" => event.id, "state" => "sent")
      expect(MonitorChannel).to have_received(:broadcast_to).with(user, hash_including(id: :"quest-board-#{board.id}"))
    end

    it "logs a short one as short, and a rest not at all" do
      run(:mark_workout_day, { amount: :five })
      run(:mark_workout_day, { day: 3, amount: :rested })

      expect(user.action_events.sole.data["Duration"]).to eq(5)
      expect(done["d3"]).to include("level" => "rested", "finish" => nil)
    end

    it "logs nothing for a rest day" do
      expect { run(:mark_workout_day, { day: 2 }) }.not_to(change { user.action_events.count })
      expect(done).to have_key("d2")
    end

    it "refuses a day that's done or isn't there" do
      run(:mark_workout_day)

      expect { run(:mark_workout_day) }.to raise_error(/already done/)
      expect { run(:mark_workout_day, { day: 9 }) }.to raise_error(/no day 9/)
    end

    it "moves on to the next day tomorrow" do
      run(:mark_workout_day)

      travel_to(1.day.from_now) { expect(run(:mark_workout_day)[:described]).to include("Day 2") }
    end

    it "is dispelled one day at a time, the finish with it" do
      result = run(:mark_workout_day)
      run(:mark_workout_day, { day: 3 })
      Familiar::Reverter.call(result[:revert])

      expect(done.keys).to eq(["d3"])
      # Day 3 stands on the same workout, done the same day.
      expect(board.data["sessions"].first["finishes"].first["undone"]).to be_nil
    end
  end
end
