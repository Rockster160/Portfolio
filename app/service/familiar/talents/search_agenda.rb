Familiar::Talents.register(
  name:        :search_agenda,
  summary:     "Find something on the calendar BY NAME, anywhere in time - context only covers " \
               "the next eight days.",
  description: <<~TXT,
    Look up something on the calendar BY NAME, anywhere in time. Your context
    only carries today plus the next eight days, so the moment they ask about
    anything outside that, this is the only way to know - and the eight days you
    can see will always contain SOMETHING that looks like a plausible answer,
    which is exactly how a wrong one gets said with confidence.

    Use it for "when is my next 1-1 with Eric", "when's the dentist again",
    "do I have anything with Andrew coming up", "when did I last do a plunge",
    "is that thing still on the calendar", "who's coming to game night". An
    entry with a guest list names each person on it and where they stand.
    Use it too before telling anyone a
    thing ISN'T scheduled - not seeing it in your eight-day window is not
    evidence it doesn't exist.

    `query` is a name fragment ("eric", "dentist", "plunge") - match on how they
    said it, not the full title. `direction` is `upcoming` for "next" (the
    default), `past` for "last time", `any` when they just want to know whether
    it exists at all. `days` bounds how far to reach, default 180.

    The matches and their ids come back to you in this same turn, so answer, or
    act with `edit_agenda_item`, right away rather than saying you'll go look.
    If it finds nothing, say so plainly - a calendar with nothing on it is a
    real answer and much better than a guess.
  TXT
  feature:     :agenda,
  args:        {
    query:     { type: :string, required: true, description: "Name fragment to match, in their words" },
    direction: {
      type:        :enum,
      required:    false,
      default:     :upcoming,
      values:      Familiar::AgendaSearch::DIRECTIONS,
      description: "Which way to look from now",
    },
    days:      { type: :integer, required: false, default: 180, description: "How far to reach in days (1-1095)" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Search the calendar", resolved: {} } },
  label:       ->(_payload, _ctx) { "Search calendar" },
  execute:     ->(payload, ctx) {
    query     = payload[:query].to_s.strip
    direction = (payload[:direction].presence || :upcoming).to_sym
    days      = (payload[:days] || Familiar::AgendaSearch::DEFAULT_DAYS).to_i
    found     = Familiar::AgendaSearch.call(user: ctx.user, query: query, direction: direction, days: days)
    rows      = Familiar::AgendaSearch.rows(found[:items], ctx.user, found[:sources])
    facing    = { past: "before now", any: "either side of now" }.fetch(direction, "from now on")

    {
      searched: query,
      looking:  facing,
      days:     days,
      items:    rows,
      total:    found[:total],
      how:      (
        if rows.any?
          "Nearest first#{" - #{rows.length} of #{found[:total]} shown" if found[:total] > rows.length}. " \
            "Answer from THIS, not from what you remember being on the calendar. Give the one they " \
            "asked about in your own words, with the day and time; don't read the list back. An " \
            "entry marked as somebody else's is on a shared calendar and is not theirs to do - but " \
            "its `home by` is still the answer to \"when is she back\", and to anything they want " \
            "to line up behind it. To change one, call `edit_agenda_item` with its id - every " \
            "entry here is editable and they all work the same way. An entry marked `repeats` is " \
            "one date of a standing rule: changing it changes THAT DATE, which is almost always " \
            "what they meant. Pass `series=true` only when they said every one of them."
        else
          "NOTHING across #{days} days. Tell them plainly that there's nothing on the calendar for " \
            "it - that is the real answer and they need it. Do not offer a nearby item as though it " \
            "might be the one, and do not guess at a day. Offer to put it on if they want."
        end
      ),
    }.compact
  },
)
