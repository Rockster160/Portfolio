Familiar::Talents.register(
  name:        :remove_builder_item,
  summary:     "Take an item off a Stock or Meals page (once List and Meal Builders) for good.",
  description: <<~TXT,
    Take an item off one of their Stock or Meals pages (called List Builders
    and Meal Builders before) entirely, so it's no longer there to pick at all: "we don't buy that cereal any more, take it off the
    pantry", "get rid of the old protein shake on my food builder". The item
    and everything kept with it (its stock, its calories) go together.

    `builder` and `item` are the names as they are now; `builder` can be just
    the kind ("my stock", "the meal builder") when they have one page of it.
  TXT
  feature:     :lists,
  args:        {
    builder: { type: :string, required: true,  description: "Page name, from lists.builders" },
    item:    { type: :string, required: true,  description: "The item to take off" },
    kind:    { type: :string, required: false, description: "\"stock\" or \"meals\", when two pages share a name" },
  },
  confirm:     ->(payload, ctx) {
    builder = Familiar::Builders.resolve(ctx.user, payload[:builder], kind: payload[:kind])
    item = Familiar::Builders.find_item!(builder, payload[:item])

    resolved = { builder_model: builder.class.name, builder_id: builder.id, builder_name: builder.name, item: item[:name] }
    { summary: "Take #{item[:name]} off #{builder.name}?", resolved: resolved }
  },
  label:       ->(payload, _ctx) { { title: "Remove #{payload[:item]}", sub: "🧺 #{payload[:builder_name]}" } },
  merge_key:   ->(payload) { "remove_builder_item:#{payload[:builder_model]}:#{payload[:builder_id]}:#{payload[:item].to_s.downcase}" },
  supersedes:  true,
  level:       2,
  execute:     ->(payload, _ctx) {
    builder = Familiar::Builders.find(payload[:builder_model], payload[:builder_id])

    was, at = Familiar::Builders.change!(builder) { |items|
      at = items.index { |i| i[:name].to_s.casecmp?(payload[:item].to_s) }
      raise "#{payload[:item]} isn't on #{builder.name} any more" if at.nil?

      [items.delete_at(at), at]
    }

    {
      builder: builder.name,
      item:    was[:name],
      revert:  {
        op:      "updated",
        model:   builder.class.name,
        id:      builder.id,
        before:  Familiar::Builders.before(now: nil, was: was, at: at),
        summary: "put #{was[:name]} back on #{builder.name}",
      },
    }
  },
  receipt:     ->(result, _ctx) { "Took #{result[:item]} off #{result[:builder]} ✓" },
)
