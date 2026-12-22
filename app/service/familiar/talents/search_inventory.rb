Familiar::Talents.register(
  name:        :search_inventory,
  summary:     "Find where a physical thing is, or what's in a box.",
  description: <<~TXT,
    Find a PHYSICAL thing, or find out what's in a box. The inventory is the
    labelled boxes and bins around the house and everything filed inside them,
    several levels deep: a room, a box in it, a box in that.

    Use it for "where's the tent", "which bin are the christmas lights in",
    "do we still have any AA batteries", "what's in the camping tote", "what
    did I put in the attic". None of it is in your context - not one box, not
    the top-level names - so this is the ONLY way you know any of it. Guessing
    a location out loud is worse than useless here: they will go and look.

    `query` is what to find, in their words ("tent", "christmas lights",
    "drill bits"). It matches the name, the quick notes and the description,
    and NOT the path, so it finds the THING rather than everything that
    happens to sit under a box with that word in its name.

    `inside` is WHERE to look, and it takes the name of a box ("the garage",
    "camping tote"). With a `query` it narrows the search to that box and
    everything under it. On its OWN it means "what's in here" and lists what
    that box directly contains.

    `inside: "everything"` is the WHOLE inventory rather than any one box: the
    boxes at the top of the tree, plus how many boxes and how many things there
    are altogether. That is the call for "what can you tell me about my
    inventory", "what are my top level boxes", "how much have I got filed" -
    anything asking about the inventory ITSELF rather than a thing in it. Start
    there when they want to dig down, and open a box from the answer.

    Every row comes back with a `#HANDLE` off its label, where it lives, how
    many things it holds if it's a container, and whether it has photos. The
    handle is what the other inventory talents take, so answer or act in this
    same turn rather than saying you'll go and look. If a photo would answer
    it better than words, `show_inventory_image` puts it in front of them.

    Coming back empty is a real answer and they need it - "there's nothing in
    the inventory called that" sends them to look somewhere else, where a
    guess sends them to the wrong shelf. This is about physical things in
    boxes: a shopping list is `lists`, and a thing to do is not here at all.
  TXT
  feature:     :inventory,
  args:        {
    query:  { type: :string, required: false, description: "What to find, in their words" },
    inside: { type: :string, required: false, description: "Name of a box to look in, or \"everything\" for the top of the tree" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Look in the inventory", resolved: {} } },
  label:       ->(_payload, _ctx) { "Search inventory" },
  execute:     ->(payload, ctx) {
    found  = Familiar::Inventory.search(user: ctx.user, query: payload[:query], inside: payload[:inside])
    rows   = Familiar::Inventory.rows(ctx.user, found[:items])
    listed = found[:container] && payload[:query].blank?

    {
      searched: payload[:query].presence,
      inside:   (found[:container]&.name || ("the top level" if found[:root])),
      items:    rows,
      total:    found[:total],
      counts:   found[:counts],
      how:      (
        if found[:root]
          "The boxes at the TOP of the tree#{" - #{rows.length} of #{found[:total]}" if found[:total] > rows.length}, " \
            "and `counts` is the whole inventory: #{found.dig(:counts, :boxes)} boxes holding " \
            "#{found.dig(:counts, :items)} things. Give them the shape of it - the figures and the " \
            "top-level names - and open any one of them with `inside` again."
        elsif rows.any? && listed
          "What's directly inside #{found[:container].name}#{" - #{rows.length} of #{found[:total]}" if found[:total] > rows.length}. " \
            "Anything marked as holding things is a box with more inside it, which you can open " \
            "with `inside` again. Tell them in your own words; don't read the list back."
        elsif rows.any?
          "Nearest match first#{" - #{rows.length} of #{found[:total]} shown" if found[:total] > rows.length}. " \
            "Answer from THIS. Say WHERE the thing is - the path is the whole point of the answer - " \
            "and give it the way they'd walk to it. To change one, pass its `#HANDLE` to " \
            "`edit_inventory_item`."
        elsif found[:container]
          "NOTHING in #{found[:container].name} matching that. Say so plainly - it isn't in there, " \
            "and that is worth knowing. Offer to look somewhere else, or across the whole inventory."
        else
          "NOTHING in the inventory matching that. Say so plainly rather than naming a box that " \
            "sounds close - they will go and open it. It may simply never have been filed; offer " \
            "to add it if they tell you where it lives."
        end
      ),
    }.compact
  },
)
