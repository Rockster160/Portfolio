Familiar::Talents.register(
  name:        :search_events,
  summary:     "Search logged events over any span - when did I last, how many, how MUCH (sums " \
               "logged numbers like caffeine), which ones they usually have (\"my regular " \
               "drinks\"). Also finds one to edit or delete.",
  description: <<~TXT,
    Search the person's LOGGED events (ActionEvents) - the whole record, going
    back years, including what they logged elsewhere. `recent_events` in your
    context is only TODAY, so an earlier day, a count across days, or a "when
    did I last..." comes from here, as does finding the one they want removed or
    changed.

    `query` takes the app's search syntax. Bare words match the NAME or the
    NOTES (`celsius`, `phone holder`). `name:coffee` contains it, `name::Coffee`
    is exactly it, and `notes:` works the same way. Dates COMPARE with no colon
    before the operator - `timestamp>2026-07-01`, `timestamp<2026-08-01` - while
    `timestamp:2026-08-05` means that whole day and `timestamp:2026-08` that
    whole month. `OR` between alternatives, `-` or `NOT` to exclude, parens to
    group, quotes around anything with a space; terms side by side are ANDed
    (`name::PrintFailed -notes:vase`). It's already scoped to this person, so
    there's no user filter and you never need one.

    Details logged with an event are keys on its data, listed after the time on
    each row. Bare words never reach them; `data:<key>:<word>` matches a word in
    one, and `total` counts every match.

    `days` bounds how far back (default 14) - raise it, or put a `timestamp`
    bound in the query, for anything older.

    A HOW MUCH question - caffeine today, calories this week, miles this month
    - is `sums`: every number logged on the matches, added up across all of
    them, not just the rows shown. Search the span (`timestamp:today`) and
    read the key they asked about; only events that logged it count toward
    it, so there's nothing to filter out first. Never add the rows up
    yourself.

    WHAT THEY USUALLY HAVE - "my regular drinks", "the snacks I always get",
    "put all my usual drinks on a list" - is in the log already: search the
    event over a long span (`name::Drink`, `days: 365`) and read `usual`, which
    counts every match by its notes, most often first. A drink, a snack or a
    supplement is the event's name with what it was in the notes, so the
    regulars are the top of that count. Look before asking them to list
    things they have logged hundreds of times.

    Matches come back to you with their ids, in this same turn, so act on them
    right away rather than saying you'll go looking: `delete_event` with that id
    to remove one, `edit_event` to change it. If several could match, ask which.
    Don't search twice in one turn.
  TXT
  feature:     :events,
  args:        {
    query: { type: :string,  required: false, description: "Search syntax or plain words; omit to list recent" },
    days:  { type: :integer, required: false, default: 14, description: "How many days back to search (1-730)" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Search events", resolved: {} } },
  label:       ->(_payload, _ctx) { "Search events" },
  execute:     ->(payload, ctx) {
    days  = (payload[:days] || Familiar::EventSearch::DEFAULT_DAYS).to_i.clamp(1, Familiar::EventSearch::MAX_DAYS)
    query = payload[:query].to_s.strip
    found = Familiar::EventSearch.call(user: ctx.user, query: query, days: days)
    rows  = Familiar::EventSearch.rows(found[:events], ctx.user)

    {
      searched: query.presence,
      days:     days,
      events:   rows,
      # `total` vs what's shown matters for a counting question ("how many
      # coffees last month") — fifteen rows is the display cap, not the answer.
      total:    found[:total],
      # Across every match, not the rows above: "how much caffeine today" is
      # `sums["Caffeine"]` on a search of today.
      sums:     found[:sums].presence,
      # Every match counted by what it was, for "what do I usually have".
      usual:    found[:usual].presence,
      how:      (
        if rows.any?
          "Most recent first#{" - #{rows.length} of #{found[:total]} shown" if found[:total] > rows.length}. " \
            "Tell them what you found in your own words - don't recite the list back as rows. " \
            "If ONE clearly matches what they wanted done, act on it now: call `delete_event` " \
            "with that id to remove it, or `edit_event` with that id to change it. If several " \
            "could match, ask which."
        else
          "Nothing matched over the last #{days} days. Tell them you couldn't find it, and ask " \
            "for another detail (a different word, roughly when) so you can look again."
        end
      ),
    }.compact
  },
)
