Familiar::Talents.register(
  name:        :set_energy,
  summary:     "Record how much energy they have today (#{Energy.sentence}): \"I'm wiped\", " \
               "\"lots of energy today\". The meal plan and the kitchen go by it.",
  description: <<~TXT,
    Records today's energy: #{Energy.sentence}. Anything that goes by
    energy uses it until the day ends - the meal plan rolls easy dishes on a
    low day - and each screen can still pick another level for itself.

    Use when they say how much they have in them: "I'm wiped today",
    "running on empty", "feeling great, lots of energy", "medium energy
    today". Not for a mood or a symptom they want logged; that's an event.
  TXT
  feature:     :lists,
  args:        {
    level: { type: :enum, required: true, values: Energy::LEVELS.values, description: Energy.sentence },
  },
  auto:        true,
  confirm:     ->(payload, _ctx) {
    level = Energy.level(payload[:level])
    raise ArgumentError, "energy is #{Energy.sentence}" if level.nil?

    { summary: "Energy: #{Energy.level_name(level)}", resolved: { level: level } }
  },
  label:       ->(payload, _ctx) { "Energy: #{Energy.level_name(payload[:level])}" },
  execute:     ->(payload, ctx) {
    level = Energy.set!(ctx.user, payload[:level])
    Menu.changed!(ctx.user)
    { energy: Energy.level_name(level) }
  },
  receipt:     ->(result, _ctx) { "Energy today: #{result[:energy]} ⚡" },
)
