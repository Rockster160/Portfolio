Buddy::Tools.register(
  name:        :skip_prompt,
  summary:     "Dismiss one question card the app posted and is waiting on, the way its Skip " \
               "button does - named by its title, or pointed at (\"skip that one\").",
  description: <<~TXT,
    Dismisses one question card the app posted and is still waiting on an
    answer to, the same as tapping its Skip button. These are the cards in the
    `pending_prompts` section of get_context. The card is what's being
    dismissed, so they say which: by its title, or by pointing at the one that
    just came up ("skip that one", "not now").
    `id` is the card's id from that list.
  TXT
  feature:     :prompts,
  args:        {
    id: { type: :integer, required: true, description: "Prompt id from pending_prompts" },
  },
  # A prompt id is whichever survey was pending that day; replaying it later
  # skips something nobody asked to skip.
  routinable:  false,
  confirm:     ->(payload, ctx) {
    prompt = ctx.user.prompts.unanswered.find_by(id: payload[:id])
    raise "no pending prompt ##{payload[:id]}" if prompt.nil?

    { summary: "Skip \"#{prompt.question}\"?", resolved: { title: prompt.question } }
  },
  label:       ->(payload, _ctx) { { title: "Skip prompt", sub: payload[:title] } },
  execute:     ->(payload, ctx) {
    prompt = ctx.user.prompts.unanswered.find(payload[:id])
    prompt.destroy
    ::Jil.trigger(ctx.user, :prompt, prompt.with_jil_attrs(status: :skip))
    { prompt_id: payload[:id] }
  },
  receipt:     ->(_result, _ctx) { "Skipped it ✓" },
)
