Buddy::Tools.register(
  name:        :redo,
  summary:     "Put back the last thing undo took away.",
  description: <<~TXT,
    Reverses the most recent undo, putting back what it took away. Use when,
    right after an undo, they say "redo that", "actually put it back", "no,
    keep it", "undo the undo".

    Only ever the last undo. Something changed since it is kept, and the
    reply says so; pass that on as it comes. When there's nothing to redo,
    say so plainly.
  TXT
  args:        {},
  routinable:  false,
  confirm:     ->(_payload, ctx) {
    undo = Undo::Finder.newest_undo(ctx.user)
    raise "nothing to redo" if undo.nil?

    { summary: "Put back #{undo.reverts.title}?", resolved: { redo_summary: undo.reverts.title } }
  },
  label:       ->(payload, _ctx) { { title: "Redo", sub: payload[:redo_summary] } },
  execute:     ->(_payload, ctx) { { summary: Undo.redo(ctx.user) } },
  receipt:     ->(result, _ctx) { result[:summary].to_s.presence || "Put back." },
)
