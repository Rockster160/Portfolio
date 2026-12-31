Familiar::Talents.register(
  name:        :mark_ingredient,
  summary:     "Mark an ingredient as one the household always has (\"we always have onions\") or " \
               "never assumes it has (\"don't assume we have saffron\"), for the meal plan's " \
               "shopping.",
  description: <<~TXT,
    Sets how the meal plan counts an ingredient that no Stock page tracks.
    `always`: counted as on hand, so it's never on the shopping list ("we
    always have onions", "assume we've got salt"). `never`: counted as needed
    until a Stock page has it ("never assume we have saffron", "always check
    for pine nuts"). `auto` takes the mark off, so fresh things count as
    needed and the rest as on hand again. A mark covers every ingredient with
    all its words: "salt" covers "kosher salt". A Stock page that tracks the
    ingredient still decides by its count.
  TXT
  feature:     :lists,
  args:        {
    name:   { type: :string, required: true, description: "The ingredient, as they said it" },
    assume: { type: :enum, required: true, values: %i[always never auto], description: "How it's counted" },
  },
  auto:        true,
  confirm:     ->(payload, _ctx) {
    name = payload[:name].to_s.squish
    raise ArgumentError, "which ingredient?" if name.blank?

    { summary: "#{name}: #{payload[:assume]}", resolved: { name: name, assume: payload[:assume] } }
  },
  label:       ->(payload, _ctx) {
    case payload[:assume].to_s
    when "always" then "#{payload[:name]} always on hand"
    when "never" then "#{payload[:name]} never assumed on hand"
    else "#{payload[:name]} counted as usual"
    end
  },
  execute:     ->(payload, ctx) {
    plan = Menu::Plan.new(ctx.user)
    plan.mark!(payload[:name], payload[:assume])
    marks = plan.ingredients.reject { |item| item[:assume] == :auto }
    { marks: marks.map { |item| { name: item[:name], assume: item[:assume] } } }
  },
  receipt:     ->(result, _ctx) {
    groups = result[:marks].group_by { |mark| mark[:assume] }
    said = { always: "Always on hand", never: "Never assumed" }.filter_map { |assume, title|
      names = groups[assume]&.map { |mark| mark[:name] }
      "#{title}: #{names.join(", ")}" if names.present?
    }
    ["Marked ✓", *said].join("\n")
  },
)
