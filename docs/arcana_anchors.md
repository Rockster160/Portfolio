# Anchors

How to schedule something against a moment that **moves**.

A prophecy says "6am". Sunset isn't 6am — it drifts a minute a day, and the number you'd have to write down changes. An anchor is a named time you feed from a spell, and anything scheduled against it re-resolves whenever you feed it again.

```
Anchor.set("sun:sunset", at, "2026-08-19")     # a spell writes the time
prophecy: sun:sunset-5m                        # a spell runs 5 minutes before it
```

Nothing in Ruby knows what "sunset" means. `trash:pickup`, `school:bell`, `tide:high` work exactly the same way the moment you write one — there is no list of allowed anchors to add yourself to.

## The key

```
domain:event
```

Lowercase letters, digits and underscores on each side of the colon. It's normalized (downcased, trimmed) on save, and unique per user. That's the whole rule — `sun:sunset` and `shift_2:start` are equally valid.

An anchor exists independently of whether it currently has any times on it. That matters: a prophecy naming an anchor with nothing upcoming stays **valid** and starts working again the moment you feed it. Only a key that was never created is an error.

## Using one in a prophecy

Put the expression in a spell's **Prophecy** field. It composes with real prophecies through the existing `|`, and the soonest still wins:

```
sun:sunset-5m                    5 minutes before the next sunset
sun:sunrise+30m                  half an hour after the next sunrise
trash:pickup-1h                  an hour before the bins go out
sun:sunset-5m | 0 6 * * *        whichever comes first
```

### Offsets

A sign, a number, and a unit. Units are `s`, `m`, `h`, `d`, `w`, and they chain:

```
-5m        -1h30m       -3h30m       +2d       -1w       -1w2d
```

**The unit is required.** `sun:sunset-5` is rejected rather than guessed at — five of *what* is exactly the kind of ambiguity that puts an automation an hour off.

The offset participates in resolution rather than being applied afterwards. At 20:21, with sunset at 20:24, `sun:sunset` still resolves to tonight but `sun:sunset-5m` has already gone by and rolls to tomorrow. That's what you want: "5 minutes before sunset" is a moment that has passed.

### Pinning one occurrence

Put the occurrence's identifier in brackets:

```
sun:sunset[2026-08-19]-5m        5 minutes before THAT sunset, and no other
```

Brackets rather than another colon, because the colon already separates domain from event and an identifier is usually a date — `sun:sunset:2026-08-19-5m` would leave both the third colon and the trailing `-5m` to be inferred. Delimiting ends the identifier explicitly, so it can hold **anything**: dates, spaces, slashes, even something shaped like an offset.

```
trash:pickup[week 32]            spaces are fine
sun:sunset[-5m]-1h               an identifier that looks like an offset, and a real offset
```

A pinned expression is a **one-shot**. Once that occurrence is past there is no next one and it stops resolving, so the spell's next run goes blank. That's deliberate — but it means you don't want a pinned prophecy on a spell you expect to keep firing.

### Several anchors at once

`|` already meant "whichever comes first", and anchors join it on equal footing:

```
sun:sunset-5m | trash:pickup-1h              two anchors
sun:sunset-5m | trash:pickup-1h | 0 6 * * *  two anchors and a prophecy
```

The soonest wins, and the spell re-resolves when **either** anchor moves.

## Feeding an anchor from Arcana

```
at = Date.new(2026, 8, 19, 20, 24)::Date
a = Anchor.set("sun:sunset", at, "2026-08-19")::Anchor
```

| Call | Does |
|---|---|
| `Anchor.set(key, at, id)` | Upsert a time. Creates the anchor if it's new. |
| `Anchor.set(key, at)` | Append a time with no identifier. |
| `Anchor.remove(key, id)` | Drop that one occurrence; the anchor stays. |
| `Anchor.clear(key)` | Drop every occurrence; the anchor stays. |
| `Anchor.destroy(key)` | Forget the anchor entirely. |
| `Anchor.next(expression)` | The next time, offsets and pins included. |
| `Anchor.list` | Every anchor you have. |
| `Anchor.prune(key)` | Trim history now (writes do this anyway). |
| `Anchor.vow(expr, name, scope, data)` | Make a vow against one occurrence. |
| `Anchor.release(expr, name)` | Remove it again. |

### The identifier is what makes a refresh safe

Writing the **same identifier** replaces that occurrence. Writing **no identifier** appends a new one.

So a spell that restates the same eight days every hour should pass the date as the identifier — it converges on eight rows instead of piling up 192 a day. Reach for the un-identified form only when each write really is a new, distinct moment.

### Feeding several days

```
day = Universal.get("day")::Hash
at = day.get("sunset")::Date
id = at.format("%Y-%m-%d")::String
a = Anchor.set("sun:sunset", at, id)::Anchor
```

## Vows, and when to use one instead

A **prophecy** is the right tool for "every sunset, forever" — it re-arms itself and needs nothing feeding it. `Anchor.vow` is for one occurrence at a time: a pre-event reminder, a leave-by alert, anything you schedule in response to something rather than on repeat.

```
s = Anchor.vow("sun:sunset-5m", "porch-lights", "porch_lights", {})::Vow
```

That fires the `porch_lights` attunement five minutes before the next sunset, with whatever data you pass reaching the spell as its input. It's keyed by (occurrence, name), so calling it again for the same occurrence updates that row rather than stacking another (and un-fires it, if it had already run, so a moved occurrence can bring it round again) — and different names on the same occurrence stay separate.

It refuses to schedule a moment that has already gone by, rather than creating something that fires the instant it exists.

The vow is bound to the **occurrence**, so if that time later moves the vow moves with it — and won't fire at the time it was originally set for. If the occurrence is deleted, the vow goes with it.

## What happens when a time moves

Writing an occurrence re-resolves everything hanging off it, immediately:

- **Prophecy spells** are re-saved, so `next_cast_at` is recomputed from the new answer. They don't wait until their next run to notice.
- **Derived vows** follow the specific occurrence they were bound to.
- **A move into the past removes the vow** rather than letting it fire the instant it lands — the same answer `Anchor.vow` gives when asked to create one there. Only a vow the write actually *moved* is affected; one that is simply due and waiting on the runner is left alone.

This is the reason anchors are worth a record rather than a prophecy string. A prophecy resolves once and is then a fixed stamp; an anchor keeps the question, so a forecast that shifts three minutes at 4pm moves tonight's 8:19pm spell to 8:22pm without anyone re-running anything.

A vow is bound to an **occurrence**, not to the anchor. An anchor may be hourly, daily or weekly, so there is no "near enough" window that's right for all of them — the identity is. If the occurrence is deleted, its pending vows go with it.

Already-started vows are left alone; their automation is underway.

## How long times are kept

Past occurrences are kept **by count, not by age** — the last 10 per anchor.

Counting rather than ageing is deliberate. A fixed window like "7 days" keeps 168 rows for an hourly anchor and loses last week's for a weekly one. Keeping the last 10 always spans 10 of that anchor's own intervals, whatever they are.

Past ones are kept at all because a **positive** offset fires after the moment: `sun:sunset+1h` is still pending an hour later, and the occurrence it's bound to has to still be there. An occurrence a pending vow is bound to is never pruned, however old it is.

Pruning happens on write, so a feeder that runs regularly needs no cleanup spell.

## When it isn't understood

Two different kinds of wrong, treated differently on purpose.

### Unreadable — blocks the save

No amount of setting things up later makes these mean anything, and a prophecy that can't be read resolves to nothing, which is indistinguishable from a spell with no schedule. It would just quietly stop running. So the save is rejected and says why:

| You wrote | You get |
|---|---|
| `sun:sunset-5` | `couldn't read the offset … like sun:sunset-5m (units: s, m, h, d, w)` |
| `not a cron` | `couldn't read "not a cron" as a cron or an anchor` |

The check only runs when the prophecy actually changes, so an older spell with an unreadable prophecy can still stamp `last_cast_at` after a run. Otherwise it would stay pending and re-run in a loop.

### Not there yet — warns, and saves

An anchor that doesn't exist is a **warning**, not an error. Writing the spell before its feeder is a perfectly reasonable order to work in, and blocking it would force everyone to build in one particular sequence:

```
school:bell doesn't exist yet. Known anchors: sun:sunset, trash:pickup
```

The spell saves, the warning appears on save, and nothing else happens. If the prophecy names several anchors, it schedules off whichever ones *are* ready and warns about the rest — so `trash:pickup-1h | school:bell-15m` runs off pickup while bell is still hypothetical.

The moment the anchor is created and fed, the spell picks it up with no edit: feeding an anchor re-resolves every prophecy that names it. The warning stops appearing on its own.

### Confirming it worked

The **Next run** column on the spell row shows the resolved time and how far off it is. A dash means nothing resolved — either every anchor it names is still empty, or it's a placeholder waiting on one.

## The weather crystal

The **Weather Refresh** spell is the one fetch everything else reads. Hourly, or
on demand via the `weather-refresh` invocation, it stores the whole OpenWeather
payload in the `weather` crystal and writes the `sun:sunrise` / `sun:sunset`
occurrences from that same response:

```
crystals["weather"] = { forecast: <full onecall body>, fetched_at: <iso8601> }
```

`WeatherService` reads it before considering a fetch of its own, so the familiar's
`check_weather`, the Today briefing and anything else are quoting the same
numbers rather than three independently-timed fetches. Reading it costs nothing
and bills nobody, so unlike a live fetch it works outside production too. It's
home-only — a named place still has to be looked up — and a crystal older than
three hours is ignored rather than trusted, so a feeder that has actually
stopped doesn't leave the familiar quoting yesterday.

`hourly` is deliberately NOT excluded from the request. The dashboard cell needs
per-hour icons and temps, and the point of one shared crystal is that a single
fetch serves everybody.

### Reaching the dashboard

The cell doesn't fetch — it subscribes to the `weather` Monitor channel, the
same way the calendar and printer cells do:

```
Weather Refresh ──> weather crystal ──> Monitor.refresh("weather")
                                               │
                                     Weather Monitor  (attunement monitor:weather)
                                               │
                                     Monitor.broadcast("weather", …)
                                               │
                                        the dashboard cell
```

**Weather Monitor** is the only thing that broadcasts, and it reads the crystal
rather than fetching. That matters twice: the hourly refresh nudges it after
writing, and the cell's `resync()` on connect lands there too — so a dashboard
opening at 3pm gets the 3pm forecast immediately instead of waiting for the top
of the hour, and a reconnect costs nothing.

No `refreshInterval`, and no polling: the push IS the update, and it arrives at
the top of each hour, which is exactly when hourly data changes. The api key
stayed on the server as a side effect — the browser has no reason to hold it, so
`show.html.erb` no longer ships it to the page.

## Anchors the app feeds itself

Three domains don't need a spell. `AnchorFeedWorker` restates them every five minutes from what the app already knows, so a rule can be hung off something on the calendar without anybody writing a feeder first.

```
agenda:start          every upcoming item, by its id
agenda:end            the same items' end times
agenda:leave          the travel-derived leave-by, where a drive is known
agenda:<any word>     items whose name — or whose calendar's name — contains that word
agenda:meeting        the same, plus every timed event with other people on it (invite attendees or guests)
chore:<any word>      the days a chore comes round, by its name, short name or an alias
vow:start             one-off vows the person made by hand
```

The key is the subscription. `agenda:interview` exists because somebody made a rule about interviews, and the feeder fills whatever keys are there; `agenda:dentist` works the same way the moment it is created, with no code change. An underscore in the word reads as a space, so `agenda:parent_teacher` matches "Parent teacher conference".

Re-feeding converges rather than piling up, because every occurrence is identified. A one-off is identified by its row id; a recurring occurrence by its rule and its date, so the identifier survives the phantom becoming a real row. Anything that stops qualifying — cancelled, renamed, pushed past the horizon — has its occurrence dropped. Only ahead of now: past occurrences are the history the anchor deliberately keeps.

**A repeat counts whether or not it is a row yet.** Agenda keeps recurring occurrences as phantoms until something touches them or they come due, and a key reads them exactly as the calendar draws them — overrides, detached rows and excluded dates included. So `agenda:shower-15m` works on every occurrence of a daily task rather than only the ones that already exist.

Each key holds the earliest `KEEP_AHEAD` occurrences inside the horizon. The horizon has to be long so a yearly key has anything to answer with at all, and a daily key inside the same window would be 120 rows restated every five minutes — where nothing ever resolves further ahead than the next occurrence plus its offset.

**Completion is deliberately not a filter.** An anchor answers WHEN, and ticking something off does not move it: "ten minutes after my interview" has to survive marking the interview done, which is the obvious thing to do the moment it ends. "…unless it's already done" is a question about state, and a schedule asks that with a condition (`ScheduleCondition`) instead of having the time disappear underneath it. Cancelled is different and is dropped — a cancelled thing isn't happening at all.

The state check that pairs with a key is worth writing down, because the obvious way round doesn't work: look for the DONE one and expect it to be **missing**, rather than looking for an outstanding one and expecting it to be found. A search can only ever see rows that exist, so "is there an outstanding one" has nothing to find on precisely the day the nudge is wanted — where a completion is always a row when it's there, which makes its absence a fact.

```
anchor:       chore:shower+7h
condition:    { find: :chore_completions, query: 'name:"Shower" is:today', expect: :missing }
```

### A recurring task is a chore, not a calendar item

`chore:` exists because `agenda:` looked like it covered this and didn't. The shower, the bins, the pills, feeding the dog — anything on a chore schedule comes due as a chore and usually never appears on the calendar at all. A rule anchored to `agenda:shower` was accepted, read back as waiting, and went a whole day without firing: six Shower calendar items had been made by hand in five months, and none of them that morning.

A chore has **no clock time** — it comes due for a whole chore-day — so an occurrence lands on the instant that day begins, which is `ChoreDay`'s 4am cutoff and the same moment every other chore surface starts calling it due. The hour of a nudge is then the offset:

```
chore:shower+7h       11am on a day the shower is due
chore:bins+18h        10pm on a day the bins go out
chore:shower          4am, which is almost never what anybody meant
```

`Anchor.describe` reads that back as a time of day rather than a gap — "11am when shower is due" — because "7 hours after the next shower" is the same fact said the long way round.

Two things are different here from the other domains. The day a chore **comes round** is not the same question as whether it can be done today: `Chore#matches_day?` answers true for every date after an overdue one, so `strictly_matches_day?` is what the feeder asks. And **today still counts** after 4am has gone, where a finished event would be dropped — a chore-day is live until it rolls over, and `next_occurrence` already moves its comparison by the offset, so this morning's 4am resolves to this morning's 11am.

Completion is not a filter here either, for the same reason as everywhere else: a daily chore comes round today whether or not it's been ticked, and the condition is what keeps the nudge quiet.

Any other domain is left alone by the feeder. `sun:sunset` is fed by a spell, and nothing here will empty it or invent it.

## Familiar

`check_anchor` gives the assistant read access:

- `check_anchor` with a `key` — when that anchor is next, optionally shifted by an `offset`
- `check_anchor` with no key — every anchor and its next time, which is also how it discovers what exists

That's enough for "when's sunset?", "when do the bins go out?", and for reasoning that needs the time to answer something else ("do I have time for a walk before dark?").

`schedule_reminder`'s `anchor` argument is the write side, and the only one: "half an hour before any interview" is `agenda:interview-30m`, and the reminder keeps the expression rather than the minute, so it moves when the interview does. A key in an app-fed domain is created on the spot (`Anchor.subscribe!`) because the key is the subscription; a key in any other domain has to exist already, since a feeder is a spell you write deliberately and an empty key would resolve to nothing forever.

A standing rule does not need an example of the thing to exist. With nothing booked it parks — no `fire_at` at all — and arms itself when the next occurrence appears, which is the occurrence telling it rather than anything polling. It parks again after firing if there is still nothing ahead. That is only safe while a parked rule is visible, so `ReminderPresenter` says what it is waiting on in place of a time ("30 minutes before the next interview · nothing on it yet") and `Familiar::Context` lists it, so a second copy of the same rule doesn't get set on top of one nobody can see. A **pinned** expression is refused instead: it names one occurrence, and that occurrence not being there is a mistake rather than a wait.

## See also

- `docs/arcana_attunement_syntax.md` — attunements, the other half of what makes a spell fire
- `app/models/anchor.rb` — resolution, propagation and retention
- `app/service/anchor_expression.rb` — the expression grammar
- `app/service/anchor_feeder.rb` — the app-fed domains above
