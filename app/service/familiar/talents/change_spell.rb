# Writing and changing spells. Familiar hands the request to a stronger model
# that drafts it (Scribe), and the change comes back as a card to approve:
# nothing about a spell changes from this call.
Familiar::Talents.register(
  name:        :change_spell,
  summary:     "Create, change or delete their spells (automations, which they may call tasks), " \
               "one or several in one call: drafted, checked, and shown to them as a diff to approve.",
  description: <<~TXT,
    Make a new spell, change one they have, or delete one. A spell is one of
    their automations: what it is attuned to, when it runs, and its code. They
    may still call one a task. "Add Fae toys to my Before Bed Items task",
    "make a spell that texts me when the garage is left open after 10pm",
    "turn off the sprinkler automation on rainy days", "get rid of the old
    garage cell task".

    This hands the request to a stronger model that reads their spells and
    drafts the change. It shows up in the thread a minute or so later as a
    card with the diff and Approve / Reject, and nothing changes until they
    approve it. Say that it's being drafted, never that it's done.

    `request` is your handoff to the drafter, written by you, not their
    message passed along. The drafter can't see this conversation and only
    ever touches spells, so it gets exactly the change to the spell and why:
    what the spell should do, the names, times, lists or devices it needs, and
    the reason when it shapes the change ("this replaces a daily reminder
    that added the same item, which has been cancelled"). Anything else they
    asked for in the same breath (a reminder to cancel, an item to add, a
    message to send) is yours to do with your own talents, and stays out of
    the handoff except as that kind of settled background. Write only what
    you know: no guesses filled in as facts.

    Write it fresh, opening with what the spell should do, never their
    sentence copied. "Cancel my reminder to shut the porch light and have
    the Porch Light task turn it off at 11 instead" hands over: "Make Porch
    Light also turn the porch light off at 11pm. It replaces a nightly
    reminder to do it by hand, which is already cancelled."

    **One call for the whole request, however many spells it touches.**
    "When my phone is plugged in take Charge Phone off, and when it's
    unplugged take Phone Battery Full off", "update every task that uses
    christmas_tree": ONE call, its `request` covering all of it. The drafter
    finds every spell involved and posts a card for each, from one session
    that knows how they fit together. Two calls are two drafters that can't
    see each other, and each does half the other's job.

    `spell` is the spell they mean, by name or id, when they named one. Leave
    it out when the request is about several.

    `draft` is the id of a drafted change still on their screen, when what
    they said is more for that same change ("also on Sundays", "use 9pm
    instead"). It goes to the same drafter, which remembers the change.
  TXT
  feature:     :arcana,
  args:        {
    request: { type: :string,  required: true,  description: "Your handoff: only the change to the spell, and why" },
    spell:   { type: :string,  required: false, description: "The spell they named: its name or id" },
    draft:   { type: :integer, required: false, description: "A drafted change still open, to revise" },
  },
  # A request about the spells as they stand right now.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    if payload[:draft].present?
      draft = ctx.user.spell_drafts.find_by(id: payload[:draft])
      raise "there's no drafted change with id #{payload[:draft]}" if draft.nil?

      next { summary: "More for #{draft.title}", resolved: { draft_id: draft.id, title: draft.title } }
    end

    words = payload[:spell].to_s.strip
    spell = Scribe.find_spell(ctx.user, words)
    # A name that matches nothing exactly still goes along: the drafter looks
    # through their spells itself.
    title = spell&.name || words.presence || "a new spell"
    { summary: "Draft #{title}", resolved: { spell_id: spell&.id, spell_hint: words.presence, title: title }.compact }
  },
  label:       ->(payload, _ctx) { { title: "Draft #{payload[:title]}", sub: payload[:request].to_s } },
  execute:     ->(payload, ctx) {
    if payload[:draft_id]
      draft = Scribe.follow_up!(ctx.user.spell_drafts.find(payload[:draft_id]), payload[:request])
    else
      draft = Scribe.start!(
        user:         ctx.user,
        conversation: ctx.conversation || Conversation.for_self_initiated(ctx.user),
        request:      payload[:request].to_s,
        spell:        (ctx.user.spells.find_by(id: payload[:spell_id]) if payload[:spell_id]),
        spell_hint:   payload[:spell_hint],
      )
    end
    { draft_id: draft.id, title: draft.title }
  },
  auto:        true,
  receipt:     ->(result, _ctx) { "Drafting #{result[:title]} ✍️" },
)
