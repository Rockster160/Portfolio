Familiar::Talents.register(
  name:        :recast,
  summary:     "Redo: put back the last thing dispel took away.",
  description: <<~TXT,
    Puts back what the most recent dispel took away. Use when, right after
    a dispel, they say "redo that", "actually put it back", "no, keep it",
    "undo the undo".

    Only ever the last dispel. Something changed since it is kept, and the
    reply says so; pass that on as it comes. When there's nothing to redo,
    say so plainly.
  TXT
  args:        {},
  ritual_step: false,
  confirm:     ->(_payload, ctx) {
    dispel = Dispel::Finder.newest_dispel(ctx.user)
    raise "nothing to recast" if dispel.nil?

    { summary: "Put back #{dispel.reverts.title}?", resolved: { recast_summary: dispel.reverts.title } }
  },
  label:       ->(payload, _ctx) { { title: "Recast", sub: payload[:recast_summary] } },
  execute:     ->(_payload, ctx) { { summary: Dispel.recast(ctx.user) } },
  receipt:     ->(result, _ctx) { result[:summary].to_s.presence || "Put back." },
)
