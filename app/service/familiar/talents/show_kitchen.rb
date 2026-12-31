Familiar::Talents.register(
  name:        :show_kitchen,
  summary:     "Read what's on the kitchen tablet: its recipes, quick timers, buttons, and the " \
               "timers running there.",
  description: <<~TXT,
    Reads the household's kitchen tablet: the recipes on its tabs, its quick
    timer buttons (a name and a length), its buttons that run something in
    Home Assistant, and the timers started for it that are still running.
    Use for "what's on the kitchen tablet", "what quick timers does the
    kitchen have", "which recipes are on the kitchen".
  TXT
  args:        {},
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Read the kitchen", resolved: {} } },
  label:       ->(_payload, _ctx) { "Read the kitchen" },
  execute:     ->(_payload, ctx) {
    board = Familiar::KitchenTalk.board(ctx.user)
    {
      recipes:      board.recipes.pluck(:title),
      quick_timers: board.quick_timers.map { |quick|
        { name: quick[:label], length: Recipe.short_duration(quick[:seconds]) }
      },
      buttons:      board.buttons.map { |button|
        { name: button[:name], runs: button[:entity_id] }
      },
      running:      board.timers.map { |timer| timer.slice(:name, :end_at, :paused_at).compact },
    }
  },
)
