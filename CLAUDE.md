# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Personal automation platform built on Rails 7.1.2 (Ruby 3.2.2). The core systems are:

- **Incantation**: Text/voice command processor that handles input from multiple channels (Alexa, SMS, terminal, iOS Shortcut, web chat), reached through `Incantation.speak` and `/speak`. Core file: `app/service/incantation.rb`
- **Arcana**: Custom DSL for automation workflows with invocation-attunement/pub-sub architecture. 70+ active spells. Core casting: `app/service/arcana/casting.rb`

## Commands

```bash
# Server (runs on port 3141)
bx rails server

# Background jobs (required for automations)
bundle exec sidekiq

# JavaScript bundling
npm run build           # Build once
npm run watch:js        # Watch mode

# Testing
bundle exec rspec                      # All tests
bundle exec rspec spec/models          # Model tests only
bundle exec rspec spec/path/file_spec.rb:42  # Single test at line

# Linting
bundle exec rubocop
bundle exec rubocop -A                 # Auto-correct

# Database (ALWAYS RAILS_ENV=test; development only in a Portfolio--<name> worktree, see Migrations)
RAILS_ENV=test bx rails g migration AddFooToBar   # ALWAYS generate; never hand-name
RAILS_ENV=test bx rails db:migrate
RAILS_ENV=test bundle exec annotaterb models   # Update model annotations

# Deployment (auto-deploys on master push via GitHub Actions)
bundle exec cap production deploy

# On the server, `portfolio-puma` (config/server) swaps between two copies on 3142 and 3143,
# with no gap. Its systemd unit is puma_portfolio@PORT. Changing a file in config/server means
# installing it there by hand (config/server/setup.sh)

# Familiar iOS app: regenerate the Xcode project from ios/familiar/project.yml
bin/familiar           # and open it in Xcode, unless Xcode is already running
bin/familiar build     # and compile for the simulator, printing only errors and warnings
bin/ios lists build # the same for the Lists app (ios/lists), which shares ios/familiar/Shared/Core
bin/ios familiar check # compile a copy of its own (simulator and Mac), leaving the real project alone
bin/ios familiar needs mac watch  # put "Install Familiar on Mac/Watch" on the Claude list
```

After any Swift change, or adding, moving or renaming a file under `ios/familiar` or `ios/lists`,
Claude runs `bin/ios familiar check` and `bin/ios lists check` and fixes what they print, then runs
`bin/familiar` (and `bin/ios lists` when Lists changed) so the real project is current for the next
Run. Those only regenerate, and only when something changed. Never `bin/ios <app> build` or any
other xcodebuild against the real project or Xcode's own build folder: building and installing
belong to the person running Xcode, and an unsigned build from here once replaced the installed
Mac app. So a turn with Swift changes lists "Install on <devices> from Xcode" under Needs you.

Those same devices go on the Claude list: `bin/ios familiar needs mac watch` (iphone, ipad, mac,
watch, or `all`), and the item comes off once that device opens a newer build. Name ONLY the
devices the change reaches. Installing is slow, so a Mac-only behavior or a watch-only look is
`mac` or `watch` alone, and `all` is for a change every device runs.

"Reaches" means the changed behavior actually runs on that device and matters there, not that
the file compiles into its target. Code a device builds but never uses doesn't count: a location
fix doesn't reach an iPad that has never been granted location. A device where the change makes
no difference worth an install, such as a Mac at a desk for a fix to readings taken on the move,
doesn't count either. When it isn't obvious which devices use a feature, check
`app_devices` (permissions, and which devices send that kind of submission) with
`.claude/prod-query.sh` before listing them. The usual answer is one device.

## Architecture

### Service Layer (`app/service/`)

Core business logic lives here, not in models or controllers:

- `incantation.rb` - Main automation orchestrator
- `arcana/casting.rb` - Arcana casting engine
- `arcana/parser.rb` - Arcana code parsing
- `arcana/runes/` - Arcana rune modules (text, email, sms, tesla, crystal, etc.)
- `incantation/` - Incantation action modules (tesla.rb, sms.rb, printer.rb, etc.)
- `familiar/` - the Familiar: talents, lore, rituals, omens

### WebSocket Channels (`app/channels/`)

23 ActionCable channels for real-time features:
- `incantation_channel.rb` - Command/response
- `monitor_channel.rb` - Dashboard updates
- `list_json_channel.rb` - Real-time list sync

### Background Jobs (`app/workers/`)

Sidekiq workers with cron scheduling (sidekiq-cron):
- `ProphecyWorker` - Runs every minute for spell prophecies and vows
- `CastWorker` - Casts spells
- `ReceiveEmailWorker` - Processes inbound emails

### Arcana Attunement Syntax

Arcana uses advanced search syntax similar to GitHub:
```
email:from:hunter body:challenge     # Email from "hunter" with "challenge" in body
incant:/open|close/ garage           # Regex match on spoken commands
event:add name:ANY(food drink)       # Event logging invocations
```

Built-in attunements: `monitor`, `email`, `sms`, `websocket`, `event`, `list`, `contact`, `incant`, `summons`, `enchantment`, `relay`, plus prophecy scheduling.

## Key Models

- `Spell` - Automation spell definitions with attunements and prophecies
- `Vow` - A spell invocation held for a set time
- `ActionEvent` - Event logging (food, drinks, workouts, etc.)
- `List`/`ListItem` - Todo lists with real-time sync
- `Summons` - Survey/question system for user input

## Migrations

**A migration filename carries the real clock time, always.** Use the generator
(`rails g migration`), or take the timestamp from the machine
(`date -u +%Y%m%d%H%M%S`). Never hand-write one, and never round it.

Rounded stamps — `20260806000001`, `20260731230000` — are the tell that a batch
was named by hand. They collide across branches, they sort by invention order
rather than the order things actually happened, and a run of them ending
`000001`…`000006` is unreadable. Several already shipped that way; they are
applied in prod and must NOT be renamed, because the filename IS the key in
`schema_migrations`. The rule is for every one after them.

**Where to run one.** Always the test database: `RAILS_ENV=test bx rails db:migrate`. In
the primary checkout, the development database is yours and is never migrated. A worktree
(`Portfolio--<name>`) has its own copy of development (`config/checkout_database.rb`), and
its session migrates that too, with `bx rails db:migrate`, so the branch can be tried
straight away. A Feature Builder worktree shares development, so there it stays test only.

**Taking something away takes two deploys.** A deploy migrates while the previous release is
still serving, and it keeps serving until the new one answers `/up`. So stop using a column or
table in one deploy (`self.ignored_columns += [...]` for a column), and drop it in the next,
inside `safety_assured { ... }`. `strong_migrations` stops a drop, rename or type change that
isn't wrapped (`config/initializers/strong_migrations.rb`). Never wrap one just to get past it.

**Another session's migration.** In a shared checkout, a migration file you didn't write
may not have been run yet. The spec boot prints a "Not migrated yet" note and runs
everything else against `db/schema.rb`. Leave the file alone. Don't run it, move it aside
or edit it; it's that session's work in progress.

## Schema comments (HARD RULE)

**A blank line ALWAYS separates the `# == Schema Information` block from
whatever follows it**, in models, factories and fixtures alike. Never write a
comment directly under the block's closing `#`.

```ruby
#  user_id    :bigint           not null
#

# Rules the person set up for which readings to keep.
class ReadingRule < ApplicationRecord
```

`annotaterb` rewrites the whole run of comment lines at the top of the file,
so a comment chained onto the block is part of it as far as annotate is
concerned, and the next `annotaterb models` deletes it without a word.

## Markdown: two renderers, one syntax

Markdown is rendered in two places: `app/service/markdown.rb` for every page
the server draws, and `app/javascript/src/pages/familiar/markdown.js` for the
Familiar app,
which renders in the browser because replies stream in. **Any syntax added to
or changed in one goes into the other in the same change**, with a case in
each one's spec (`spec/services/markdown_spec.rb`,
`spec/javascript/familiar_markdown_spec.rb`). Drawers (`+++ Title` … `+++`) and
image sizes (`![alt|300x200](url)`) are in both.

**Every input whose text is rendered as markdown has
`class="emoji-autocomplete"`**, which is all the `:name` emoji and icon lookup
and the Cmd+B / Cmd+I / Cmd+E hotkeys need — including inputs drawn by
JavaScript.

The two disagree on purpose in a few places — `*x*` is bold on the site and
italic in the Familiar app, and the app strips the familiar's `[[mood:]]` markers — so the rule is
about new syntax, not about forcing those to match.

## Code Style

Configured in `.rubocop.yml`:
- 100 character line length
- Double quotes for strings
- Block braces style (always braces)
- **Symbols are the default — ALWAYS.** Strings are only for user-facing values: titles, descriptions, error messages, actual text rendered on a page, multi-word labels. Anything that functions as a key, identifier, enum, flag, type tag, icon name, status, scope, action, etc. MUST be a symbol — even if it ends up interpolated into a string or passed to the DB (both handle the symbol→string conversion automatically). Default to `:foo`; only reach for `"foo"` when the value is genuinely user-facing text.

### Whitespace & Indentation (CRITICAL)

These rules are non-negotiable and apply to ALL Ruby code:

1. **No line should start or end with `.`** Keep chains on one line, use intermediate variable reassignment, or chain with consistent open/close blocks.
   ```ruby
   # WRONG
   Summons
     .where(id: 44045)
     .active.first

   # RIGHT — single line
   Summons.active.where(id: 44045).first

   # RIGHT — intermediate variable reassignment
   scope = Summons.active
   scope = scope.where(id: 44045)
   scope.first

   # RIGHT — chained with consistent open/close blocks
   @list = ListBuilder.joins(
     list: :user_lists,
   ).where(
     user_lists: { user_id: current_user.id },
   ).find_by!(
     parameterized_name: params[:id],
   )
   ```

2. **No skipped indent levels.** Applies everywhere: assignments, hash values, method args, conditions. Wrap multiline expressions in parentheses so indentation increments naturally.
   ```ruby
   # WRONG
   result = if condition
              something
            else
              other
            end

   # RIGHT
   result = (
     if condition
       something
     else
       other
     end
   )
   ```

3. **Heredocs must have dedicated open/close lines** — never inline at the end of a method call, and never dangling after `=` on the next line.
   ```ruby
   # WRONG — inline
   ::Arcana.cast(user, <<~'ARCANA')
     code_here
   ARCANA

   # WRONG — dangling assignment
   code =
     <<~ARCANA
       code_here
     ARCANA

   # RIGHT — method arg
   ::Arcana.cast(user,
     <<~'ARCANA',
       code_here
     ARCANA
   )

   # RIGHT — assignment on same line
   code = <<~'ARCANA'
     code_here
   ARCANA
   ```

## Arcana Code Validation & Testing

All new/modified spell code MUST go through both steps before deploy:

1. **Validate** — `Arcana::Validator.validate!(code)` in a spec. Catches invalid casts, duplicate variables, undefined references, unknown classes, content-block/positional-arg mismatches (e.g. raw Keyval blocks as Summons.create data), and bare variables where content blocks are expected.
2. **Test** — a temporary behavioral spec that runs `::Arcana.cast(user, code, input_data)` with representative inputs and asserts the EXPECTED RESULT: correct branch taken, correct args passed to downstream `Spellbook.X` calls (stub `Arcana::Runes::Spellbook#execute` to capture them), correct `Incantation.speak(...)` text (stub `::Incantation.speak`), correct side effects on crystals/records, both positive and negative cases. Syntactic validation passes code that is logically broken — type coercions can silently produce nil, branches can be silently skipped, content blocks can wrap unexpectedly. The behavioral spec is what catches these.

**Workflow:** Write the Arcana code → validate in a spec → write a behavioral spec → run both → fix any issues → THEN write the prodExec script. Do NOT write the script first.

**`spec/lib/scripts/` must not exist.** Both specs are scaffolding: they prove the code before it goes near production, and then they are done. DELETE them in the same round you wrote them, once they're green — not "before the deploy", not "once the script has run", and never with a comment saying so. A one-off spec left behind with a note asking someone to remove it later is a chore handed to the person who asked for the feature, and it will still be there months on, failing for reasons nobody remembers. Getting rid of it is part of finishing, not part of deploying.

Anything genuinely worth keeping belongs in a spec for the thing it actually tests — the propagator, the executor, the model — under that thing's own path, written so it stands on its own without the script.

When presenting a prodExec command, confirm both steps: `Tested ✓ Validated ✓ — prodExec lib/scripts/my_script.rb`

### No DRY_RUN flag

**A prodExec script does the thing when you run it.** Never add a `DRY_RUN`
constant, a `--dry-run` switch, or any other preview mode.

It reads as caution and behaves as a trap: the script runs, prints a tidy list
of what it *would* do, exits 0, and stamps itself `# PROD: Executed`. Nothing
distinguishes that from a real run afterwards, so the change is believed to be
live when it isn't, and the discrepancy only surfaces when something downstream
breaks. It also isn't safety — it was already established that `DRY_RUN=1
prodExec` mutated production, because `cap` builds its own ssh command line and
forwards no local environment.

What to do instead, all of which are real:

- **Make it idempotent and say which branch it took.** Compare against what's
  already there and print `already applied` or `WROTE <thing>`. Re-running is
  then the preview, and its output is a fact about production rather than a
  prediction.
- **Raise on unmet preconditions.** A missing record or a half-migrated state
  should abort loudly, not print a warning and carry on.
- **Verify by reading first.** `.claude/prod-query.sh` answers "what is it now"
  without writing anything, and that's what a preview was reaching for.

## Familiar talents: the eval harness is part of the change

`lib/tasks/familiar_eval.rake` says plain sentences to the real model and checks
which talent comes back. Specs prove the plumbing; this is the only thing that
proves a description can still be FOUND. A talent whose prose reads beautifully
and never gets chosen is invisible from the inside — the reply is fluent,
something happens, and it's the wrong something.

Three obligations, and none of them is optional:

1. **A new talent needs a line in `FAMILIAR_TALENT_PROBES`** — one sentence a person
   would actually say, plus `avoid:` naming the talent it will get confused with.
   `bx rails familiar:talent_coverage` fails until it's there, free and before any spend.
   Adding the talent without the probe means nobody has ever checked the model
   can reach it.

2. **A new talent that needs RECORDS to be reachable needs them in
   `lib/familiar_eval_world.rb`** — a chore, a list item, a stashed idea. The
   world is built once, everything runs against it, and it's torn down from a
   manifest afterwards. Without the records the probe reports "unanswerable",
   which is not a pass.

   Build it with `reuse`, never a bare `create!`. It runs against the real dev
   database, so anything the person already has is theirs: use it as it stands
   and don't track it. A second "Take out the recycling" doesn't make "rename
   the recycling chore" more answerable — it makes it AMBIGUOUS, and then a
   miss gets read as a description problem when the question had two right
   answers. Look records up with a fresh query (`Ritual.where(user:)`),
   not `user.rituals`: the association caches on first read and `User.me`
   is memoized process-wide.

3. **Every misinterpretation found in real use becomes an entry in
   `FAMILIAR_EDGE_PROBES`** — the sentence as they actually said it, the talent it
   should have reached, `avoid:` for the one it did, and `note:` for what
   happened. Fix the description in the same change; the probe is what stops
   the third occurrence. Several have already come back twice wearing different
   words.

   The fields, and when each one is the right one:

   | field | for |
   |---|---|
   | `order:` | the thing was done before the wait that was supposed to hold it |
   | `args:` / `never_args:` | right talent, wrong arguments |
   | `once:` | it made two of something they asked for one of |
   | `run:` + `effect:` | **did it actually happen?** dispatches the call for real and asks the database |
   | `steps:` | several turns, each a cold start — continuity, a thing then its dispel |
   | `seed:` | a precondition that's only true for one turn (an open relay question) |
   | `expect_reply:` | the words are the point — a term taught last turn coming back understood |
   | `talent: :none` | the honest answer is a question, and any call is the failure |
   | `theme:` | it went wrong in one companion's voice (`"suki"`), so the persona is part of the setup |

   A `seed:` reply has to be `direction: :inbound, state: :delivered`. History
   replays only delivered replies, so one seeded as `:sent` is silently dropped
   and the probe runs without the history it was written for.

   **`run:`/`steps:`/`seed:`/`effect:` run inside a transaction that is always
   rolled back**, so nothing they write survives. Only talents on
   `FAMILIAR_EVAL_EXECUTABLE` are ever dispatched — an allowlist, so a run of the
   suite can't text anyone or start a print.

4. **A `needs:` is a KEY into `lib/familiar_eval_needs.rb`, never a sentence.** It
   goes and looks. Taking a probe's word for it filed ten real failures under
   "not answerable" in the 21 Aug run, with the records sitting in the database
   the whole time. `bx rails familiar:talent_coverage` rejects a key that isn't there.

```bash
bx rails familiar:talent_coverage  # free: does every talent have a sentence?
bx rails familiar:eval_talents     # the sweep + the edge cases (REAL API CALLS)
bx rails familiar:eval_edges       # only the ones that have gone wrong before
bx rails familiar:eval             # the canned scenarios: voice, not talent choice
bx rails familiar:eval_world       # build the world and leave it up, to poke by hand
bx rails familiar:eval_world_clear
```

Two failures the harness itself used to cause, worth knowing because both read
as the familiar being broken: an acting talent was answered with `note: "resolved but
not run"`, and the model dutifully said the thing hadn't landed; and a leading
`[[mood:]]` marker was judged as stray output when production consumes it.
Both are fixed — an acting talent now resolves for real and stops short of the
side effect, so a name matching nothing still fails and a name matching
something reads as success.

EVERY run writes `tmp/familiar_eval/report.md`, and that file is meant to be handed
straight to an agent. It holds three things: each probe that missed, with the
sentence, what it reached for, what it said, the known incident and the file
that owns the wording; each turn that tripped a mechanical check; and — for a
scenario run, which has no automatic verdict at all — every turn beside the
`want:` saying what a pass looks like, so the judging happens in a file instead
of in a scrollback that gets read once and lost.

## Environment

Key env vars in `.env`: `PORTFOLIO_OPENAI_KEY`, `PORTFOLIO_TESLA_CLIENT_ID`, `PORTFOLIO_TWILIO_*`, `PORTFOLIO_S3_*`, `PORTFOLIO_SLACK_HOOK`

Database: PostgreSQL with uuid-ossp and pg_stat_statements extensions.
