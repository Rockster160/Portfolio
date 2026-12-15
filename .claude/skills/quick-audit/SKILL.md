---
name: quick-audit
description: A small Daily Audit over everything since the last audit of either kind, done and fixed in one pass in this checkout - the notes left for the audit, misfires, unbacked claims, failed talents and errors. For a working session in the Portfolio repo.
argument-hint: "[which findings to take or leave]"
---

Audit the Familiar activity since the last audit ran, then fix what it found,
here, in this checkout. It is the Daily Audit and `/daily-audit` in one pass,
over a shorter stretch and without a report in between. `$ARGUMENTS` may say
which findings to take or leave ("only the notes", "not Suki").

If this session can't write files, say so and stop.

## 1. Gather the window

```bash
bash .claude/quick-audit.sh
```

The window opens where the last audit closed: the newest Daily Audit prompt or
the last quick audit to finish, whichever is later. It closes now. The script
prints the window, the message counts per thread, every note left for the
audit with the companion message it was written under, the whole Familiar
transcript, every talent run with its payload and time, the claims the turn
caught with nothing behind them, and the errors reported.

Read all of it. Don't sample. A talent run's time against its reply's time is
what shows whether something ran before or after the reply said it had.
`bash .claude/prod-query.sh` opens anything further. See "WHERE THE DAY IS" in
`DailyAudit.data_map` (`app/service/daily_audit.rb`) for the tables, and
`DailyAudit.standing_rules` for what has already been answered and is not a
finding.

## 2. Find what went wrong

- **Every note is a finding**, or part of the one it belongs to. A note is
  somebody pointing straight at a problem, usually the message it was written
  under.
- **Misfires**: anything that didn't do what was plainly asked, answered
  wrongly, said a thing had happened when no talent run backs it, fired twice,
  or fired never. Cite the message id.
- **Unbacked claims**, **failed talent runs** and **errors**, as the script
  lists them.

Before fixing, check each still stands: `git log --since` and
`gh run list --workflow "Deploy after merge" --limit 10` for a fix already
out, `changes` and `git status` for one sitting here, `gh pr list` for a
builder already on it. A record may have been changed by hand since, so read
it as it is now before writing a backfill for it.

## 3. Decide, don't ask

Never stop to ask. The point of the run is that it makes the changes without
anyone watching it. Where a fix depends on a choice nothing settles (two
plausible behaviors, a product call, something that may be intended), pick the
option that best serves what the person was plainly after, do it, and write the
choice down for the reply. They go over the decisions once everything is done
and tweak whatever they'd have chosen differently.

A note asking for something new ("I should be able to...") is built, not
deferred, unless doing it would break the HARD RULES or reach other people.

## 4. Fix each one by what it is

Exactly as `/daily-audit` step 4 lays out
(`.claude/skills/daily-audit/SKILL.md`): a code fix with a spec that fails on
the old code, a `FAMILIAR_EDGE_PROBES` entry for a wrong talent or wrong
arguments, run against the old code first, a claim entry, a prodExec script for
a backfill, a NOT FINDINGS line for something that's fine as it is. Run the
specs for every file touched and rubocop on the changed Ruby. Record each change
with `changes add`.

Production is read-only from here, and **nothing this does may message,
notify or push to anyone**. That covers a script, a backfill and a spell as
much as the session itself.

## 5. Close the window

Once every finding is fixed or skipped:

```bash
bash .claude/quick-audit.sh --done
```

The next run starts where this one's window ended. A run that stops before
this reads the same window again next time, which is the point.

## 6. Reply

One line for each finding, in order: what went wrong, in words that need no
report to follow, and what was done or why nothing was. Present each script as
`Tested ✓ Validated ✓ — prodExec lib/scripts/<name>.rb`. Then **Skipped**,
**Needs you** and the commit lines, as CLAUDE.md lays out.

Then **Decided**: every choice made without asking, one line each - what was
decided and the option not taken - so they can be changed in one reply. Left
out when there were none.
