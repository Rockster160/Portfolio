# Their Today briefing's own settings: the prompt they add to every one, and
# which built-in parts it carries. The same as the Briefing page.
Buddy::Tools.register(
  name:        :edit_briefing,
  summary:     "Change what their daily Today briefing includes from now on: add, change or " \
               "remove their own standing instructions for it, or switch parts like weather off.",
  roster:      ->(user) { Buddy::BriefingPrefs.paragraphs(user).map { |para| para.truncate(80) } },
  description: <<~TXT,
    Change what every Today briefing carries from now on. "Add a countdown
    to Memorial Day to my briefing", "remind me to exercise in my morning
    briefing", "stop putting the weather in my briefing", "take the
    countdown out".

    Their briefing has a prompt of their own, added to every one, in
    paragraphs; theirs are listed after this. `add` is a new paragraph,
    written as an instruction to the companion writing it ("Tell them how
    many days are left until Memorial Day, Monday 31 May 2027."). `remove`
    is a few words from the paragraph to take out. To change one, remove it
    and add the new one in the same call.

    `[jil:ID]` in a paragraph runs that Jil task each time a briefing is
    written and puts in what it returns, and a task returning nothing leaves
    it out that day. That's how a part comes only on some days, or carries
    live data.

    `leave_out` and `include` switch built-in parts off and on, by name,
    comma-separated: #{Buddy::BriefingPrefs::PARTS.values.pluck(:label).join(", ")}.
  TXT
  args:        {
    add:       { type: :string, required: false, description: "A new paragraph for their briefing prompt" },
    remove:    { type: :string, required: false, description: "A few words from the paragraph to take out" },
    leave_out: { type: :string, required: false, description: "Built-in parts to switch off, comma-separated" },
    include:   { type: :string, required: false, description: "Built-in parts to switch back on, comma-separated" },
  },
  # A setting they can see and say again to undo, like the text size.
  level:       1,
  routinable:  false,
  confirm:     ->(payload, ctx) {
    prefs  = Buddy::BriefingPrefs
    paras  = prefs.paragraphs(ctx.user)
    paras -= [prefs.paragraph!(ctx.user, payload[:remove])] if payload[:remove].present?
    paras << payload[:add].to_s.strip if payload[:add].present?
    parts  = prefs.parts_from(payload[:include], true).merge(prefs.parts_from(payload[:leave_out], false))
    changed = payload[:add].present? || payload[:remove].present?
    raise "say what to add, remove, leave out or include" if !changed && parts.empty?

    {
      summary:  "Change your briefing?",
      resolved: { prompt: (paras.join("\n\n") if changed), parts: parts },
    }
  },
  label:       ->(payload, _ctx) {
    { title: "Briefing", sub: Array(payload[:parts]&.keys).join(", ") }
  },
  execute:     ->(payload, ctx) {
    parts = payload[:parts].to_h
    Buddy::BriefingPrefs.save!(ctx.user, prompt: payload[:prompt], parts: (parts if parts.any?))
    {
      prompt: Buddy::BriefingPrefs.prompt(ctx.user),
      off:    Buddy::BriefingPrefs.off(ctx.user).map { |part| Buddy::BriefingPrefs::PARTS[part][:label] },
    }
  },
  receipt:     ->(result, _ctx) {
    off = Array(result[:off])
    ["Briefing updated ✓", ("Left out: #{off.join(", ")}" if off.any?)].compact.join(" · ")
  },
)
