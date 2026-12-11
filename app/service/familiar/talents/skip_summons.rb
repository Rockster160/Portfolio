Familiar::Talents.register(
  name:        :skip_summons,
  summary:     "Dismiss one question card the app posted and is waiting on, the way its Skip " \
               "button does - named by its title, or pointed at (\"skip that one\").",
  description: <<~TXT,
    Dismisses one question card the app posted and is still waiting on an
    answer to, the same as tapping its Skip button. These are the cards in the
    `pending_summonses` section of get_context. The card is what's being
    dismissed, so they say which: by its title, or by pointing at the one that
    just came up ("skip that one", "not now").
    `id` is the card's id from that list.
  TXT
  feature:     :summons,
  args:        {
    id: { type: :integer, required: true, description: "Summons id from pending_summonses" },
  },
  # A summons id is whichever survey was pending that day; replaying it later
  # skips something nobody asked to skip.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    summons = ctx.user.summonses.unanswered.find_by(id: payload[:id])
    raise "no pending summons ##{payload[:id]}" if summons.nil?

    { summary: "Skip \"#{summons.question}\"?", resolved: { title: summons.question } }
  },
  label:       ->(payload, _ctx) { { title: "Skip summons", sub: payload[:title] } },
  execute:     ->(payload, ctx) {
    summons = ctx.user.summonses.unanswered.find(payload[:id])
    summons.destroy
    ::Arcana.invoke(ctx.user, :summons, summons.with_arcana_attrs(status: :skip))
    { summons_id: payload[:id] }
  },
  receipt:     ->(_result, _ctx) { "Skipped it ✓" },
)
