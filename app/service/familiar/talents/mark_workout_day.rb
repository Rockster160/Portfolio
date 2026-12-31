Familiar::Talents.register(
  name:        :mark_workout_day,
  summary:     "Mark a day of their workout plan done (\"done with my workout for today\", \"day 5 is " \
               "done\"), logging the workout too. Only for someone with a workout plan.",
  description: <<~TXT,
    Mark a day of their workout plan done. Use it when they say they did the
    plan's workout: "I finished today's workout", "did my stretches", "check
    off day 5". It logs the workout as well, so this one call is the whole
    record of it.

    `day` is the day's number, when they say one; leave it out for the day the
    plan is on. `amount` is how much they did, and all of them count as the
    day done:
      full    all of it (the default)
      ten     about the first 10 minutes
      five    about 5 minutes
      rested  they rested instead; nothing is logged

    Be as glad about five minutes or a rest as about the whole thing.
  TXT
  feature:     :events,
  args:        {
    day:    { type: :integer, required: false, description: "The day's number, when they said one" },
    amount: { type: :enum, required: false, values: TrainerPlan::LEVELS.keys, description: "How much of it they did; full when unsaid" },
    plan:   { type: :string, required: false, description: "The plan's name, when they have several and say which" },
  },
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    board = Familiar::WorkoutPlans.resolve(ctx.user, payload[:plan])
    plan = TrainerPlan.new(board)
    day = payload[:day].present? ? plan.day(payload[:day]) : plan.current_day
    raise "the plan has no day #{payload[:day]} - it runs to #{plan.days.size}" if day.nil?
    raise "#{Familiar::WorkoutPlans.describe(day)} is already done" if day.done?

    described = Familiar::WorkoutPlans.describe(day)
    { summary: "Mark #{described} done?", resolved: { board_id: board.id, day_id: day.id, described: described } }
  },
  label:       ->(payload, _ctx) {
    amount = { ten: "10 min", five: "5 min", rested: "Rested" }[payload[:amount].to_s.to_sym]
    { title: payload[:described].to_s, sub: amount }
  },
  merge_key:   ->(payload) { "mark_workout_day:#{payload[:board_id]}:#{payload[:day_id]}" },
  level:       2,
  execute:     ->(payload, ctx) {
    board = ctx.user.quest_boards.trainer.find(payload[:board_id])
    event = TrainerPlan.new(board).mark!(payload[:day_id], level: payload[:amount].presence || :full)
    board.broadcast_saved
    {
      action_event_id: event&.id,
      described:       payload[:described],
      revert:          {
        op:      "plan_day",
        model:   "QuestBoard",
        id:      board.id,
        day:     payload[:day_id],
        summary: "unmarked #{payload[:described]}",
      },
    }
  },
  receipt:     ->(result, _ctx) { "Marked #{result[:described]} done ✓" },
)
