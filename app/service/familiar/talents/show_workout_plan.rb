Familiar::Talents.register(
  name:        :show_workout_plan,
  summary:     "Pull up their workout plan (workout chart, workout calendar) in the thread: every " \
               "day to tap done, with its video. Also answers which workout is today's.",
  description: <<~TXT,
    Put their workout plan in this conversation, live: today's workout with its
    video and a Done button, and every day of the plan to tap off. Use it when
    they ask for it - "pull up my workout chart", "show my workout calendar",
    "what's my workout today", "I'm ready to work out".

    The card lands just above your reply, and it is the plan itself, so tapping
    it is all they need. You get back how many days are done and which is next.
    Say a short line about today's and leave the rest to the card. Days carry
    no dates: one that was missed is never owed, so never call them behind.
  TXT
  feature:     :events,
  args:        {
    plan: { type: :string, required: false, description: "The plan's name, when they have several and say which" },
  },
  auto:        true,
  answers:     true,
  acts:        true,
  confirm:     ->(payload, ctx) {
    board = Familiar::WorkoutPlans.resolve(ctx.user, payload[:plan])
    { summary: "Show #{board.name}", resolved: { board_id: board.id, title: board.name } }
  },
  label:       ->(payload, _ctx) { "Show #{payload[:title] || "workout plan"}" },
  execute:     ->(payload, ctx) {
    board = ctx.user.quest_boards.trainer.find(payload[:board_id])
    Familiar::WorkoutPlans.post!(conversation: ctx.conversation, user: ctx.user, board: board)
    Familiar::WorkoutPlans.summary(board).merge(how: "The plan is in the thread just above your reply.")
  },
)
