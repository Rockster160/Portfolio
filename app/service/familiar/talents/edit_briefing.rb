# Their Today briefing's prompt, a line at a time: the same prompt the Briefing
# page edits.
Familiar::Talents.register(
  name:        :edit_briefing,
  summary:     "Change what their daily Today briefing includes from now on: add, change or " \
               "remove a line of it, or how often a line comes up.",
  roster:      ->(user) { Familiar::BriefingPrefs.prompt_lines(user).map { |line| line.truncate(80) } },
  description: <<~TXT,
    Change what every Today briefing carries from now on. "Add a countdown
    to Memorial Day to my briefing", "remind me to exercise in my morning
    briefing now and then", "stop putting the weather in my briefing", "only
    mention chores on weekdays".

    Their briefing is a prompt, one line each, listed after this. A line is
    either a built-in part by its marker (#{Familiar::BriefingPrefs::PARTS.values.map { |p| "[#{p[:marker]}]" }.join(" ")})
    or an instruction to the companion writing it ("Tell them how many days
    are left until Memorial Day, Monday 31 May 2027."). `add` is a new line,
    put at the end. `remove` is a few words from the line to take out. To
    change a line, remove it and add the new one in the same call.

    A line can end in braces saying how often it comes up: {25%} is a chance
    on each briefing, {max 1 per 3 days} or {max 2 per week} caps how many
    briefings it's in, and {weekdays}, {weekends}, {mon wed fri} or
    {cron: * * 1-5} limit the days; several go together with a comma,
    {weekdays, 25%}. "Now and then" with no number is {25%}.

    `[arcana:ID]` in a line runs that spell each time a briefing is written
    and puts in what it returns, and a spell returning nothing leaves the line
    out that day.
  TXT
  args:        {
    add:    { type: :string, required: false, description: "A new line for their briefing, braces and all" },
    remove: { type: :string, required: false, description: "A few words from the line to take out" },
  },
  # A setting they can see and say again to undo, like the text size.
  level:       1,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    raise "say what to add or remove" if payload[:add].blank? && payload[:remove].blank?

    lines  = Familiar::BriefingPrefs.prompt_lines(ctx.user)
    lines -= [Familiar::BriefingPrefs.line!(ctx.user, payload[:remove])] if payload[:remove].present?
    lines << payload[:add].to_s.squish if payload[:add].present?
    text = lines.join("\n")
    begin
      Familiar::BriefingPrefs.lines(text).each { |line| Familiar::BriefingPrefs.rules(line[:rules]) }
    rescue ArgumentError => e
      raise e.message
    end

    {
      summary:  "Change your briefing?",
      resolved: { prompt: text, added: payload[:add].presence, removed: payload[:remove].presence },
    }
  },
  label:       ->(payload, _ctx) {
    { title: "Briefing", sub: [payload[:added], payload[:removed] && "without #{payload[:removed]}"].compact.join(" · ") }
  },
  execute:     ->(payload, ctx) {
    # Emptied is the default prompt, which is what save! hands back.
    { prompt: Familiar::BriefingPrefs.save!(ctx.user, prompt: payload[:prompt]) }
  },
  receipt:     ->(_result, _ctx) { "Briefing updated ✓" },
)
