require "rails_helper"

# A trainer board runs on the phone: sets ticked off, weights carried forward
# and stepped up, a finish that logs the workout. These drive the real module
# in node.
RSpec.describe "the trainer board rules (JS-side)" do
  let(:out) { JsRunner.output("spec/javascript/trainer_rules_runner.js", symbolize: true) }

  it "reads a pasted plan a line at a time" do
    expect(out[:parsed]).to eq([
      { name: "Goblet squats", weight: 25, sets: 3, measure: "reps", reps: "10" },
      { name: "Romanian deadlifts", sets: 3, measure: "reps", reps: "8–12" },
      { name: "Plank", sets: 3, measure: "time", seconds: 45 },
      { name: "Bent-over rows" },
      { name: "Push-ups", sets: 3, measure: "reps", reps: "AMRAP" },
      { name: "Farmer carry", weight: 50, sets: 2, measure: "time", seconds: 60 },
    ])
  end

  it "starts at the exercise's starting weight, and the session at the first set" do
    expect(out[:firstSuggestion]).to eq(weight: 25, up: false)
    expect(out[:firstTap]).to eq(weight: 25, startedAt: true)
  end

  it "moves a set already done to a weight typed after it" do
    expect(out[:rowWeightFixed]).to eq(40)
  end

  it "takes a set back on a second tap" do
    expect(out[:undone]).to eq(undone: true, slots: 1)
  end

  it "logs a finished workout backdated to its first set, with what was done" do
    expect(out[:finish]).to eq(minutes: 42, sets: 5, total: 7)
    event, invocation = out[:payloads]
    expect(event).to eq(
      kind:      "event",
      name:      "Workout",
      notes:     "Full-body",
      timestamp: out[:startedIso],
      data:      {
        Duration:  42,
        Sets:      5,
        Exercises: "Goblet squats 10, 10, 12 @ 25 lbs\nBent-over rows 1×8 @ 40 lbs\nPlank 1×38s",
        source:    "trainer",
      },
    )
    expect(invocation).to include(kind: "invocation", invoke: "workout_logged")
    expect(invocation[:data]).to include(workout: "Full-body", minutes: 42, action: "finish")
    expect(out[:found]).to be(true)
  end

  it "leaves a finished workout alone until it's reopened" do
    expect(out[:refusedAfterFinish]).to eq("finished")
    expect(out[:finishAgain]).to be_nil
    expect(out[:afterReopen]).to eq(finished: false, undone: true, tap: true)
  end

  it "steps the weight up only after every set was done" do
    expect(out[:wednesday][:squats]).to eq(weight: 30, up: true)
    expect(out[:wednesday][:rows]).to eq(weight: 40, up: false)
    expect(out[:wednesday][:last]).to include(weight: 40, sets: 1, complete: false)
    expect(out[:wednesday][:plank]).to be_nil
    expect(out[:wednesday][:tapped]).to eq(30)
  end

  it "holds the weight where a set came up short of its reps" do
    expect(out[:shortSuggestion]).to eq(weight: 25, up: false)
  end

  it "counts a set before the day's start hour toward the day before" do
    expect(out[:lateNight]).to eq("2026-11-25")
  end

  it "shows the workout picked, else the one going, else the day's" do
    expect(out[:opensOn]).to eq(
      friday:          "legs",
      tuesday:         "full",
      picked:          "full",
      pickedGone:      "legs",
      going:           "legs",
      pickedOverGoing: "full",
    )
  end

  it "forgets old and empty days, but not a finish still being sent" do
    expect(out[:pruned]).to eq(["oldPending", "kept", "today"])
  end
end
