---
name: handoff
description: Send everything uncommitted in this checkout to a Feature Builder on the Mini and clear it from here. The builder commits it as Byte, opens the PR as ByteSlime and sees it through like any build, with the conversation behind it so it can answer PR comments. Pending production scripts go along as Prod Scripts.
argument-hint: "[a few words on what the work is]"
disable-model-invocation: true
---

Notes: "$ARGUMENTS"

Hand off the work in this checkout as a Feature Builder PR, caught up with
master first. Nothing is pushed to GitHub here, and nothing is committed but
that merge. `bin/handoff` snapshots everything uncommitted and
sends it to the Mini, along with:

- the brief you write;
- this conversation;
- each production script in `lib/scripts/` that hasn't run yet and that the
  brief or the conversation names. That folder is shared by every worktree, so
  a script never named here is left for the work it belongs to.

Once the Mini has it, `bin/handoff` clears it from this checkout:

- **The files:** each file handed off goes back to master's copy.
- **Local commits on master:** these went too, so master goes back to where
  it left `origin/master`. Another branch keeps its commits.
- **Production scripts:** the ones sent are deleted here.
- **Edits made during the handoff:** a file changed after the snapshot was
  taken stays as it is. Nothing is lost.

This session doesn't lose the work, though. `bin/handoff` opens a worktree on
the handoff's branch (`~/code/Portfolio--handoff-<stamp>`, set up by `wt` like
any other) and the session goes on there, with all of it in place, while the
builder has it:

- **Follow-ups:** edit there, and `/handoff` again from there. That sends only
  what changed since the last handoff, to the same build and PR, and clears
  nothing: the worktree just moves on to the new handoff's branch.
- **Staying in step with the builder:** once the builder has taken what was
  sent, the worktree follows the builder's branch, so whatever it does for PR
  comments shows up here too. Edits made here that aren't handed off yet stay
  on top. That pull runs on its own: before every prompt in a session there
  (a hook in `.claude/settings.local.json`), and at home the moment the
  builder pushes (Rails has Byte sync). An edit here that clashes with the
  builder's comes back with conflict markers, which the hook's output names;
  resolve them before anything else.
- **From anywhere:** all of it goes through Rails, GitHub and the house's
  public address for the Mini, so it works away from home. Offline, the work
  is all still here; it catches up on the first prompt back online.
- **When it's live:** Rails has the laptop clear it away the moment the
  handoff ships: the worktree, its databases and its branch. A session still
  in it is never pulled out from under: the hook tells it on its next prompt,
  and it leaves on its own (step 6). Edits in it that weren't handed off keep
  it until they are, or are dropped. Away from home, any Portfolio prompt
  does the same clearing in the background.

Nothing is given up on trust:

- **Tracked from the start:** Rails records the handoff before anything is
  sent. Its chip on Byte's hero shows where it is (not sent, sent, building,
  in review, deploying) until the build that has it is live, and turns red
  ("stranded") if a message never reached the build, the build ends
  unmerged, or it merges without the builder confirming it took the work.
- **The original stays here:** the snapshot is a local branch named after
  the handoff (`handoff-<stamp>`) until Rails says it shipped. Byte deletes
  it then, after the deploy that made it live, and no sooner.
  `bin/handoff --restore <name>` puts it back, uncommitted.
- **`bin/handoff --list`** shows every handoff from here still on its way,
  and why any is stranded.

When the PR merges, a normal pull brings it in. If the builder finishes
after opening a PR, the Mini deletes its copies.

The builder takes it from there, as it does any build:

- It names the branch.
- It commits the work as Byte in logical groups, unrelated changes included.
- It opens the PR as ByteSlime, and Familiar shows the build's card and progress.
- It sends the scripts to /system/production_scripts.
- It answers PR comments using the conversation.
- It lands the PR when you approve it.

If `FAMILIAR_BUILD_ID` is set, this session is a Feature Builder or a `/q`. Its
work goes out with `builder-pr open`, so say so and stop.

## Attribution

Nothing this skill writes carries Claude Code's attribution: no
`Co-Authored-By` or `Claude-Session` trailer, and no "Generated with Claude
Code". The work is Byte's. This overrides any attribution guidance the
session was given.

## 1. Read what's going out

- `git status` and `git diff HEAD`. Read every untracked file in full,
  because nothing is sent unread.
- `git log origin/master..HEAD`: local commits master doesn't have go too.
  In a handoff's worktree (on a `handoff-` branch), those are the earlier
  handoffs, already sent: only `git diff HEAD` and untracked files go.
- **Everything goes:** this work, other sessions' work, and unrelated changes
  alike. Don't stop to ask about any of it.
- **The one exception is a secret.** If a file looks like it holds one (keys,
  tokens, credentials, a dump of real data), stop and name it. `bin/handoff`
  refuses `.env` files and keys by itself.

## 2. Catch up with master

In a handoff's worktree (on a `handoff-` branch), run `bin/handoff --pull`
instead and skip the rest of this step: the builder keeps its branch up with
master, and the pull brings this worktree up with the builder.

Anywhere else, worktree or not, from the root of this checkout:

```bash
zsh -ic 'cd <checkout root> && catchUp' < /dev/null
```

It merges `origin/master` in and leaves the work uncommitted on top: a
fast-forward when the branch has no commits of its own, a merge commit when it
has (the one commit made here). Where master changed a file this work also
changed, the work goes back on with a three-way merge.

When it stops on conflicts, resolve every file it names:

- `git log -p -- <file>` shows what master's side changed and why. Keep both
  changes. Where they can't both hold, master's wins unless this work changes
  that on purpose, and it goes under Watch out for in the brief.
- Run the specs covering each file that conflicted, and say so under
  Checked.
- Then `zsh -ic 'cd <checkout root> && catchUp --continue' < /dev/null`, again
  until it says it is up to date.
- Never `merge --abort`, reset, or take one side of a file wholesale to get
  past a conflict. A file it says couldn't go back on at all is applied by
  hand from the patch it names, then its `stuck` list deleted.

## 3. Write the brief

Write it to `tmp/handoff_brief.md`. The builder is a fresh session. The brief is
what it writes the ticket and the PR body from, and the first thing it reads
when a comment asks a question:

- **What and why**: each change in two or three sentences, and what it's for.
  Unrelated changes each get their own entry. For one this conversation didn't
  make, say what the diff shows it doing, and that it came from elsewhere.
- **How it behaves**: from the point of view of the person using it.
- **How it works**: the design, and the non-obvious parts, as `path:line`.
- **Decided**: every choice made here and why, the ones ruled out included.
  This is what lets the builder answer "why did you…" on the PR.
- **Acceptance criteria**: what was asked, as a checklist.
- **Checked**: what ran here (specs, builds) and what it showed, or "Nothing
  yet".
- **Cause** (for a bug only): what caused it, and how many production records
  it reached.
- **Watch out for**: anything unfinished, doubtful or deferred, and what must
  happen before the deploy. Leave this section out when there is nothing.
- **Production scripts**: each one in `lib/scripts/` this work needs run, by
  file name (`watch_log_links.rb`). Only a script named here or in the
  conversation goes along.

The whole conversation goes along as well. The brief is the summary the
builder works from, and the conversation is where it looks things up.

## 4. Send it

```bash
bin/handoff --title "<two to six words naming the work>" --file tmp/handoff_brief.md
```

What `bin/handoff` does:

- **First run:** starts a build.
- **While that build is still open:** each later run from this checkout goes
  to the same build
  and PR. The builder brings in only what's new.
- **Once it finishes:** the next run starts a new one.
- **This checkout:** cleared of what it sent, every time, unless it is a
  handoff's worktree, which keeps it and moves on to the new branch.
- **Production scripts:** a script that hasn't run is sent once. It is sent
  again only if it changes.

If it refuses, it says why. Fix that and run it again. Never work around it
with git, `gh` or a commit of your own.

## 5. Get the PR link

The reply always carries the PR's link. `bin/handoff` ends with a `PR:` line
when the build already has one, as an open build does. A new build opens its
PR some minutes later, so wait for it, in the background:

```bash
bin/handoff --wait <handoff name>
```

It prints `PR: <link>` once the builder opens it. When it fails instead, the
handoff can't reach a PR (stranded, stopped, or no PR after an hour), and the
reason it prints goes in the reply in place of the link.

## 6. Go on in the worktree

The output's `Worktree: <path>, on handoff-<stamp> …` line names the
worktree. Switch this session into it with the EnterWorktree tool, passing
that `path`, so later edits land on top of the handed-off work. From a
handoff's worktree, it's the one already in use, and there's nothing to switch.

When there's no `Worktree:` line, `wt` couldn't make one (the output says
why), and the work is on the branch alone.

When the hook says the handoff is live, this worktree is done:

- **Nothing left in it:** leave it with ExitWorktree (`action: keep`), then
  run `bin/handoff --prune` from the main checkout, which removes it. The
  work is on master, and a pull there brings it in.
- **Edits that weren't handed off:** ask whether to hand them off (a new
  `/handoff` from here, which starts a new build) or drop them. Once they're
  gone either way, leave as above.

After that the session works in the main checkout the normal way. The next
thing asked for is built there, never in a new worktree of its own unless the
user asks for one.

## 7. Reply

Once the link is in hand, three lines:

- The PR's link.
- The build it started, or the open build it added to; its questions arrive
  in the primary Familiar thread.
- That the session goes on in the worktree (named), on the handoff's branch,
  and a `/handoff` from there sends only what's new. Name any file it left
  behind in the original checkout because it changed after the snapshot.
