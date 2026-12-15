Familiar::Talents.register(
  name:        :show_builder,
  summary:     "Read a Stock or Meals page (once List and Meal Builders): its items, stock counts, calories.",
  description: <<~TXT,
    Read one of their Stock or Meals pages, or see which ones they have. Each
    is a page of things to pick from. Stock pages were called List Builders,
    and Meals pages Meal Builders, and people still use those names, so "my
    list builder" or "the meal builder" means the same pages.

    A Stock page (a Pantry, a Fridge, Drinks) holds the things the household
    keeps stocked, each with how many are on hand and the count it's low at,
    and tapping one puts it on that page's list. A Meals page holds the foods
    and drinks they log, each with its calories, category and any alias or
    saved parts.

    Use it for "how many eggs do we have", "what's in the pantry", "what's low
    on my stock", "how many calories is the protein shake", "what's on my
    drinks builder". The page names are in `lists.builders`; the items are
    only here.

    `builder` is the page's name. When they name only the kind ("my stock",
    "the meal builder"), pass that and their one page of it is used. Leave it
    off for the list of pages themselves. `kind` ("stock" or "meals") only
    matters when a Stock page and a Meals page share a name.

    Answer from what comes back, in your own words. An item at or under its
    `low` count is running low.
  TXT
  feature:     :lists,
  args:        {
    builder: { type: :string, required: false, description: "Page name; leave off to list them all" },
    kind:    { type: :string, required: false, description: "\"stock\" or \"meals\", when two pages share a name" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Read the builders", resolved: {} } },
  label:       ->(payload, _ctx) { payload[:builder].present? ? "Read #{payload[:builder]}" : "Read the builders" },
  execute:     ->(payload, ctx) {
    next { builders: Familiar::Builders.summary(ctx.user) } if payload[:builder].blank?

    builder = Familiar::Builders.resolve(ctx.user, payload[:builder], kind: payload[:kind])
    {
      builder: builder.name,
      kind:    Familiar::Builders.label(builder),
      list:    (builder.list&.name if builder.is_a?(ListBuilder)),
      items:   builder.items.map { |item| Familiar::Builders.row(builder, item) },
    }.compact
  },
)
