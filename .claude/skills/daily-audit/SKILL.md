---
name: daily-audit
description: Read the newest Daily Audit report from production and make the changes it calls for in this checkout - code fixes with specs, claim entries, dismissed findings, and prodExec scripts for backfills. For a working session in the Portfolio repo, not for the audit's own read-only thread.
argument-hint: "[reports back] [which findings]"
---

Work through a Daily Audit report and fix what it found, here, in this
checkout. `$ARGUMENTS` may start with a number: the report that many back, so
`1` is the one before the newest. Anything after it says which findings to take
or leave ("only the briefing ones", "not the speed section").

The report was written by a read-only session that could only describe fixes.
This session makes them. If it can't write files (the Daily Audit thread itself
runs read-only), say so and stop.

The person running this has usually not read the report. Reading it here marks
it read, and they asked for the fixes so they wouldn't have to. Anything put to
them, whether a question, a status line or a reply, has to make sense without
the report. Never refer to a finding by its headline or a shorthand from the
report ("the phone half", "the merge bug"). Say what happened, when, and what
it affected, in plain words.

## 1. Read the report

```bash
bash .claude/prod-audit.sh --list   # which reports exist, and when each was written
bash .claude/prod-audit.sh [n]      # the report itself, and the thread marked read
```

Note when the report was written: everything in step 2 is measured from then.

## 2. Check each finding still stands

Each finding opens with a marker. `✅` was fixed and proven, and needs nothing.
`⚠️` (a fix shipped and didn't take) and `🔲` (still open) are the work,
`⚠️` first.

The report is a snapshot taken by a session that is gone, so before fixing
anything, check that it still needs fixing:

- **Fixed since?** `git log --since="<written at>"` and
  `gh run list --workflow "Deploy after merge" --limit 15` for a fix that went
  out after the report was written; `changes` and `git status` for one sitting
  uncommitted here; `gh pr list` for a builder already on it.
- **Is the evidence real?** Open the cited message ids with
  `bash .claude/prod-query.sh` and read the code it names. A finding whose
  evidence doesn't hold up is skipped, with the reason, not fixed.
- **Did it take?** For a `⚠️`, find what still goes wrong after the deploy
  before touching the code that deploy changed.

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

- **A bug in the code**: fix the cause, not the symptom it showed. Add a spec
  under the thing's own spec path that fails on the old code. A Familiar turn that
  reached for the wrong talent also gets a `FAMILIAR_EDGE_PROBES` entry (see "Familiar
  talents" in CLAUDE.md).
- **An unbacked claim**: put the entry the report wrote into
  `app/service/familiar/claims.rb`. Widen an existing entry for the same target
  rather than adding a second. Check it against its spec, including that the
  same words said about the world, about someone else, or as a question don't
  match.
- **A backfill, a production record or a spell**: write a prodExec script in
  `lib/scripts/`, following CLAUDE.md. Read the current state with
  prod-query first. Validate and behavior-test any Arcana in a scratch spec,
  delete that spec, and never run the script.
- **A production error**: fix it where it is raised from. The backtrace is on
  its `error_reports` row.
- **Spell speed**: only when the report found the cause. Otherwise skip it.
- **A finding that's fine as it is** (said so in an earlier reply in the Daily
  Audit thread): add a line to NOT FINDINGS in
  `DailyAudit.standing_rules`, so the next run doesn't raise it again.
- **Feature requests to merge, close or update**: check each against
  prod-query and the code first, then write a prodExec script that does all of
  them. `keep.merge!(other, title:)` merges two, and `update!` sets a
  status, title or body.
- **Feature requests worth building**: not built, unless `$ARGUMENTS` asks for
  one. List them under Skipped.
- **A setting only the person can change**: list it under Needs you.

The report's HARD RULES hold here too. Never compact, debounce, batch or
collapse messages or notifications, and change nothing without evidence for it.

Run the specs for every file touched, and rubocop on the changed Ruby. Record
each change with `changes add`.

## 5. Reply

Go down the report's findings in order, one line for each: what went wrong,
in words that need no report to follow, and then what was done, or why nothing
was. Present each script as
`Tested ✓ Validated ✓ — prodExec lib/scripts/<name>.rb`. Then end with
**Skipped**, **Needs you** and the commit lines, as CLAUDE.md lays out.

Then **Decided**: every choice made without asking, one line each - what was
decided and the option not taken - so they can be changed in one reply. Left
out when there were none.
