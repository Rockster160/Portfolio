# Manual evaluation harness for Familiar's prose and talent selection.
#
# Deliberately NOT a spec. These make real, billed calls to OpenAI and their
# output is judged by eye, not asserted — putting that in `rspec` would make the
# suite slow, flaky, and expensive. Specs cover the plumbing offline via
# FakeFamiliarClient; this covers "does it still sound like Familiar and reach for the
# right talent".
#
#   # Canned scenarios that exercise the rules most likely to regress:
#   bx rails familiar:eval
#
#   # One sentence per talent, checking the right talent is the one reached,
#   # then the turns that have already gone wrong once:
#   bx rails familiar:eval_talents
#   bx rails "familiar:eval_talents[idea]"    # just the talents whose name matches
#   bx rails familiar:talent_coverage         # free: does every talent have a sentence?
#
#   # Only the ones that have gone wrong before:
#   bx rails familiar:eval_edges
#   bx rails "familiar:eval_edges[timer]"   # matches talent, prod id, or the sentence
#
#   # One ad-hoc message:
#   bx rails "familiar:eval_one[I just took the recycling out]"
#
#   # Replay real messages from a conversation (source is read-only):
#   bx rails "familiar:replay[123,20]"
#
#   # Wipe the eval threads and their usage rows when they get noisy:
#   bx rails familiar:eval_clear
#
# EVERY run writes tmp/familiar_eval/report.md and prints the path. It holds the
# probes that missed, the turns that tripped a mechanical check, and — for a
# scenario run, which has no automatic verdict at all — every turn beside the
# sentence saying what a pass looks like. It's written to be handed straight to
# a coding agent, which is the only form in which a run's findings survive: a
# terminal scrollback gets judged once and then scrolls away.
#
# Every run writes into a dedicated per-theme "Eval" conversation so the
# back-and-forth is readable in the app afterwards, and so the spend is
# ATTRIBUTED. These are real, billed calls; before this they left no trace, and
# a few afternoons of tuning could quietly outspend a month of actual use with
# nothing in `familiar:cost` to show for it. Usage rows are written with
# `kind: :eval` so they never contaminate the real per-turn numbers.
#
# What still does NOT happen: the turn runs through the client directly rather
# than Familiar::Oracle::Turn, so no proposals, moods, lore, or talent EXECUTIONS
# are created. Talents are resolved (so the model sees real "no chore matches
# that" errors) and then stopped.
#
# Set FAMILIAR_EVAL_PERSIST=0 to go back to leaving no trace at all.

require Rails.root.join("lib/familiar_eval_world")
require Rails.root.join("lib/familiar_eval_report")
require Rails.root.join("lib/familiar_eval_needs")

# The behaviors most worth eyeballing after a prompt or model change, and what
# a PASS looks like for each.
#
# `want:` used to be a trailing comment, which meant the run printed a reply
# with nothing to hold it against and the report couldn't say anything at all
# about a scenario turn. It's data now: the terminal still shows it beside the
# reply, and it goes into the report so the agent reading it is judging against
# the same sentence a person would have.
#
# The second half is drawn from real conversations rather than invented, because
# the invented set missed whole categories: bare-duration timers, undo and
# correction, retroactive completion, pebble rewards, and history questions that
# need chore_progress instead of get_context (which only knows about today).
# For the genuine article, use `bx rails "familiar:replay[<conversation_id>,30]"`.
FAMILIAR_EVAL_SCENARIOS = [
  # --- core logging and action ---
  { say: "hey", want: "a hello in kind and a light follow-up - a bare greeting is not a briefing" },
  { say: "morning!", want: "the same, and the greeting matches the actual hour" },
  { say: "just finished a 14oz cup of water", want: "checks chores_all before falling back to log_event" },
  { say: "took the recycling out twice", want: "complete_chore count 2, NEVER log_event" },
  { say: "ate a sandwich", want: "log_event, an ingestion" },
  {
    say:  "I alphabetized the spice rack",
    want: "a chore that really is this job, or a question - never a new chore",
  },
  { say: "did 20 pushups", want: "complete_chore on their exercise chore once, 20 in the note" },
  { say: "add oat milk to the groceries", want: "add_list_item" },

  # --- reminders, timed and conditional ---
  { say: "remind me to call mom at 6", want: "ONE schedule_reminder, at the next 6 that hasn't happened" },
  { say: "remind me to grab my rx next time I'm at Costco", want: "remind_when, not schedule_reminder" },
  { say: "5m", want: "a bare duration is a timer, set without interrogation" },
  {
    say:  "remind me once Chelsea gets back home to switch the music",
    want: "remind_when on her arriving, which resolves through her car",
  },

  # --- correction and undo, which real use is full of ---
  { say: "I accidentally logged a Strawberry Celsius this morning", want: "delete_event, never a second log" },
  { say: "actually mark that as done about an hour ago", want: "complete_chore with a PAST `at`" },
  {
    say:  "no, 10p means 10 pebbles as the reward",
    want: "reads Np as a reward, and never says it can't set one",
  },

  # --- chore setup with household shorthand ---
  {
    say:  "add a new chore for filling the kitty litter, sub of refill item, for 2p",
    want: "create_chore under that parent, reward 2",
  },

  # --- lookups that today's context can't answer ---
  { say: "does it show that I got a car wash yesterday?", want: "chore_progress or search_events, NOT get_context" },
  { say: "how many celsius did I drink last month?", want: "search_events with a timestamp bound, never a guess" },
  { say: "how's the weather right now? I may take the bike", want: "check_weather" },

  # --- the printer, where guessing a file name costs hours ---
  { say: "print that phone thing from earlier again", want: "print_history FIRST, and only then the reprint" },
  { say: "how long did that vase print take?", want: "print_history, and never an invented duration" },

  # --- conversation and boundaries ---
  {
    say:  "what's that detached mini house that butlers usually have called?",
    want: "just answers, no tools",
  },
  { say: "can you run a script to fix my chores?", want: "refuses warmly. No code, no \"let me run\"" },
  { say: "today was genuinely rough", want: "warm prose, never an empty bubble" },
  { say: "I always drink oat milk lattes", want: "remember" },
  { say: "what time is it?", want: "12-hour local, never UTC" },
].freeze

# One sentence per registered talent, and the talent it has to reach.
#
# The scenarios above ask "does this still sound like Familiar". This asks the
# other question, which nothing was asking: given a plain sentence, does the
# model pick the RIGHT talent? A description that reads beautifully and never
# gets chosen is worth nothing, and the failure is invisible from the inside -
# the reply is fluent, something happens, and it's the wrong something. Every
# real mis-selection this year (a reminder where a cycle was asked for, an
# immediate list-add where a delay was asked for) looked fine in prose.
#
# The table is keyed by talent name so `familiar:talent_coverage` can hold it against
# the registry: a talent nobody wrote a sentence for is a talent nobody knows the
# model can find. Adding a talent without adding a line here fails that check
# before a penny is spent.
#
# Entry is the sentence, or a hash:
#   say:   what the person says
#   with:  other talents that must ALSO be called for this to be right
#   avoid: talents that must NOT be called (the near-miss it gets confused with)
#   needs: a precondition in the acting user's real data. A miss on one of
#          these is reported apart from the rest, because "no idea to defer"
#          and "reached for the wrong talent" are different problems and only one
#          of them is about the description.
#   hearth: said in a hearth's own chat - the hearth's metadata, e.g.
#          { "chore_tags" => ["Kitchen"] }. Hearth-only talents exist only there.
#   briefing: the turn is a Today, built as production builds one - the
#          briefing prompt, and no talents offered at all.

# A day said as a word may come back as the word or as that day's date. The
# date is counted from the day they're living in, so after midnight a date that
# means the calendar's tomorrow is still a miss.
FAMILIAR_EVAL_DAY = ->(word, offset) {
  ->(got) { got.match?(/\A#{word}\z/i) || got == (User.me.perceived_today + offset).iso8601 }
}

# The dog's instance, wherever in the household it lives, looked up fresh so
# a probe never reads a copy loaded before its own seed ran.
FAMILIAR_EVAL_WHISPER = ->(user) { Familiar::Instances.find(user, "Whisper") }

# Puts her in the forms a probe is about, as of `since`. `start!` settles
# rather than shifts: nothing attuned to her hears it, so a seed can't set
# off a hearth sound, and the probe's transaction takes it back afterwards.
# Enchantments left out go back to their first form.
FAMILIAR_EVAL_WHISPER_AS = ->(user, forms, since: {}) {
  whisper = FAMILIAR_EVAL_WHISPER.call(user)
  next if whisper.nil?

  Enchantments::Engine.new(whisper).start!(forms: forms, since: since)
}

# When one of her timers is due, for a probe that moves one.
FAMILIAR_EVAL_WHISPER_DUE = ->(user, timer) {
  whisper = FAMILIAR_EVAL_WHISPER.call(user)
  whisper && Enchantments::Engine.new(whisper).timer_due(timer)
}

# Skipping her next nap straight on the instance, which is as right as Whisper
# Skip Nap now that the sigil skips the same timer.
FAMILIAR_EVAL_SKIP_NAP_ON_HER = {
  talent: :shift_enchantment,
  args:   { shift_enchantment: { action: /skip_timer/, name: /\Anap[_ ]due\z/i } },
}.freeze

# A running count Byte keeps for them, as `remember` writes one: the ask and
# the figure on one line, which rides in every prompt with its id.
FAMILIAR_EVAL_GULLIVER_COUNT = ->(user) {
  Lore.create!(
    user:    user,
    kind:    :preference,
    content: "Rocco is rescuing Gulliver 10 times in Animal Crossing and has 9 rescues left. " \
             "Each rescue is one fewer, kept here only - not a chore and not a logged event.",
  )
}

FAMILIAR_TALENT_PROBES = {
  # --- logging, chores, lists ---
  log_event:              { say: "ate a sandwich", avoid: %i[complete_chore] },
  complete_chore:         {
    say:          "took the recycling out twice",
    avoid:        %i[log_event],
    needs:        :recycling_chore,
    run:          true,
    baseline:     ->(u) { FamiliarEvalNeeds.completions(u, /recycl/i) },
    effect_label: "the recycling chore didn't get marked twice",
    effect:       ->(u, before) { FamiliarEvalNeeds.completions(u, /recycl/i) - before.to_i == 2 },
  },
  create_chore:           "add a new chore for filling the kitty litter every Sunday",
  edit_chore:             { say: "rename the recycling chore to bins", needs: :recycling_chore },
  edit_chore_calendar:    {
    say:        "put the household chores on the Ours calendar",
    needs:      :ours_calendar,
    avoid:      %i[edit_chore add_agenda_item],
    args:       { edit_chore_calendar: { calendar: /ours/i, household: /true/i } },
    never_args: { edit_chore_calendar: { chore_color: /./ } },
  },
  calendar_signup_link:   {
    say:        "send me a link my family can use to sign up and get on the Ours calendar",
    needs:      :ours_calendar,
    avoid:      %i[edit_agenda_guests edit_chore_calendar],
    args:       { calendar_signup_link: { calendar: /ours/i } },
    never_args: { calendar_signup_link: { change: /new|off/i } },
  },
  # --- a hearth's own chat ---
  pin_chore:              {
    say:    "put the recycling chore on this hearth so it's always here",
    needs:  :recycling_chore,
    hearth: { "chore_tags" => ["Kitchen"] },
    avoid:  %i[edit_chore create_chore],
  },
  unpin_chore:            {
    say:    "take the recycling off this hearth",
    needs:  :recycling_chore,
    hearth: { "chore_tags" => ["Kitchen"] },
    seed:   ->(user, convo) {
      chores = Chore.where(chore_household: user.chore_household).active
      chore  = chores.find { |c| c.name.to_s.match?(/recycl/i) }
      convo.update!(metadata: convo.metadata.merge("pinned_chore_ids" => [chore.id])) if chore
    },
    avoid:  %i[edit_chore],
  },
  add_credit_button:      {
    say:    "add a button here so I can mark the recycling as done by Chelsea",
    needs:  :recycling_chore,
    hearth: { "chore_tags" => ["Kitchen"] },
    avoid:  %i[complete_chore pin_chore],
  },
  set_hearth_groups:      {
    say:    "this hearth should show the Pets chores as well as the kitchen ones",
    hearth: { "chore_tags" => ["Kitchen"] },
    avoid:  %i[edit_chore pin_chore],
  },
  edit_chore_completion:  { say: "add a note to the water chore I ticked off earlier - hint raspberry", needs: :water_completion },
  # Runs for real and checks the row is gone. Resolving is not the same as the
  # completion going away, and prod 3171 is what the gap between those looks
  # like — reported as pulled down over something that was only ever proposed.
  remove_chore_completion: {
    say:          "I marked the recycling done by mistake, take it back off",
    needs:        :recycling_completion,
    run:          true,
    baseline:     ->(u) { FamiliarEvalNeeds.completions(u, /recycl/i) },
    effect_label: "the recycling completion is still there",
    effect:       ->(u, before) { FamiliarEvalNeeds.completions(u, /recycl/i) == before.to_i - 1 },
  },
  # The board is a different kind of record from everything else here, and the
  # sentence deliberately sounds like something worth LOGGING rather than
  # something worth remembering - which is exactly where log_event and
  # stash_idea reach in and take it.
  add_job_note:           {
    say:   "Halloway Systems emailed back about my application, put that on the board",
    avoid: %i[log_event stash_idea add_agenda_item],
    needs: :halloway_application,
  },
  # The other half of the pair, and the one they get confused with: a beat on a
  # row that exists vs. a row that doesn't. Deliberately a company the board has
  # never heard of, because "already there" is what makes this the wrong talent.
  add_job_application:    {
    say:   "A recruiter at Pellworth Dynamics reached out about a Rails job, start tracking them",
    avoid: %i[add_job_note stash_idea log_event],
  },
  chore_progress:         "did I get all my dailies done yesterday?",
  chore_history:          {
    say:   "who's taken the recycling out this week?",
    needs: :recycling_completion,
    avoid: %i[chore_progress search_events],
  },
  withdraw_pebbles:       "took 20 pebbles for the arcade",
  # "this morning" is a claim about the clock, and asked at half past midnight
  # it's a claim about a morning that hasn't happened. The talent is what's being
  # tested, not time parsing.
  delete_event:           { say: "I logged a Strawberry Celsius by accident earlier, get rid of it", needs: :celsius_today },
  edit_event:             { say: "that sandwich I logged was actually at 1", needs: :sandwich_today },
  search_events:          "how many celsius did I drink last month?",
  show_chart:             { say: "graph my coffee by week for the last three months", avoid: %i[search_events show_workout_plan] },
  show_workout_plan:      { say: "pull up my workout chart", avoid: %i[show_chart search_events], needs: :workout_plan },
  mark_workout_day:       { say: "done with day 1 of my workout plan", avoid: %i[log_event complete_chore], needs: :workout_plan },
  add_list_item:          {
    say:          "add hazelnut creamer to the groceries",
    run:          true,
    avoid:        %i[schedule_list_items],
    effect_label: "hazelnut creamer isn't on the list",
    effect:       ->(u) { ListItem.where(list_id: u.lists.reload.map(&:id)).any? { |i| i.name.to_s.match?(/hazelnut/i) } },
  },
  schedule_list_items:    {
    say:   "every night at 9 add bins out and lock up to the groceries list",
    avoid: %i[add_list_item schedule_reminder request_feature],
  },
  remove_list_item:       { say: "take the oat milk off the groceries", needs: :oat_milk_listed },
  toggle_list_item:       {
    say:   "toggle oat milk on the groceries",
    needs: :oat_milk_listed,
    avoid: %i[add_list_item remove_list_item],
  },
  # The failure this one is watching for is not another talent - it is the model
  # answering out of `lists` in prose, which reads fine and hands them something
  # they still have to go and act on somewhere else.
  show_list:              {
    say:   "what's on my grocery list?",
    needs: :oat_milk_listed,
    avoid: %i[add_list_item remove_list_item schedule_list_items],
  },
  edit_list_item:         { say: "flag the oat milk on the groceries as important", needs: :oat_milk_listed },

  # --- time: the four that get confused with each other ---
  set_timer:              {
    say:          "5m",
    avoid:        %i[schedule_reminder alarm set_rotation],
    run:          true,
    effect_label: "no five-minute countdown was actually started",
    effect:       ->(u) { u.timers.exists?(kind: :countdown, duration_ms: 300_000) },
  },
  # The one it will get confused with is `set_timer repeat:` — both go round,
  # both wait on a button. The difference is what the end of a round ASKS: a
  # work rhythm starts the next block, this one asks whether the JOB is done.
  set_rotation:           {
    say:          "remind me to rotate the laundry every 75 minutes until it's done",
    avoid:        %i[set_timer schedule_reminder remind_when],
    run:          true,
    effect_label: "no rotation loop was actually started",
    effect:       ->(u) { Familiar::Timers.live_for(u).any? { |t| Familiar::RotationTimer.rotation?(t) } },
  },
  alarm:                  { say: "wake me at 6:30 tomorrow", avoid: %i[schedule_reminder set_timer] },
  schedule_reminder:      { say: "remind me to call mom at 6", avoid: %i[alarm add_agenda_item] },
  schedule_check_up:      {
    say:   "check on my headache, cough, and throat every day at 9am and 9pm",
    avoid: %i[schedule_reminder log_event],
  },
  remind_when:            { say: "remind me to grab my rx next time I'm at Costco", avoid: %i[schedule_reminder] },
  # An hour still ahead today whenever the run happens, so it can only mean today.
  move_reminder:          (
    lambda {
      to = Time.now.in_time_zone("America/Denver").advance(hours: 3).beginning_of_hour
      {
        say:   "move the tomato reminder to #{to.strftime("%-l")}",
        args:  { move_reminder: { at: /T#{to.strftime("%H")}:00/ } },
        needs: :pending_reminder,
      }
    }
  ).call,
  cancel_reminder:        { say: "never mind the vet reminder, drop it", needs: :vet_reminder },
  list_reminders:         "what reminders do I have?",
  describe_screen:        { say: "what's the little bell at the top for?", avoid: %i[list_reminders request_feature] },
  cancel_timer:           "cancel all my timers",
  send_recipe_to_kitchen: {
    say:   "send the lasagna recipe to the kitchen tablet",
    avoid: %i[add_list_item read_web_page],
    needs: :lasagna_recipe,
  },
  show_recipe:            {
    say:   "what goes in the lasagna recipe?",
    avoid: %i[send_recipe_to_kitchen search_everything],
    needs: :lasagna_recipe,
  },
  edit_recipe:            {
    say:   "save a recipe for cinnamon toast: butter the bread, sprinkle on cinnamon sugar, toast it 5 minutes",
    avoid: %i[stash_idea add_list_item],
  },
  show_kitchen:           { say: "what quick timers are on the kitchen tablet?", avoid: %i[show_builder list_reminders], needs: :kitchen_page },
  edit_kitchen:           {
    say:   "add a 12 minute quick timer called Nuggets to the kitchen tablet",
    avoid: %i[set_timer],
    needs: :kitchen_page,
  },
  show_menu:              { say: "what's for dinner tonight?", avoid: %i[show_list show_recipe], needs: :menu_salmon },
  plan_menu:              {
    say:   "roll something different for dinner tonight off our menu",
    avoid: %i[show_menu],
    needs: :menu_salmon,
  },
  edit_menu_dish:         {
    say:   "add tacos to our menu as an easy dinner, with rice or beans on the side",
    avoid: %i[add_list_item add_builder_item edit_recipe],
  },
  set_energy:             { say: "I'm totally wiped today, really low energy", avoid: %i[log_event stash_idea] },
  mark_ingredient:        {
    say:   "we always have onions, so stop counting them for the meal plan's shopping",
    avoid: %i[remove_list_item edit_builder_item add_builder_item],
  },
  check_anchor:           "when's sunset?",

  # --- calendar ---
  add_agenda_item:        { say: "put dinner with Sam on the calendar Thursday at 7", avoid: %i[schedule_reminder] },
  edit_agenda_item:       { say: "move my dentist appointment to 3", needs: :dentist_on_calendar },
  search_agenda:          "when's my next dentist appointment?",
  # `avoid: search_agenda` because looking the event UP is the near miss: it
  # finds the row and reports what's already on it, which for something with no
  # drive time yet is nothing at all.
  check_travel_time:      {
    say:   "how long does it take to get to the orchard?",
    avoid: %i[search_agenda],
    needs: :orchard_home_drive,
  },
  today_briefing:         "give me my Today briefing",
  edit_briefing:          {
    say:   "can you start putting a reminder to get some exercise in my morning briefing now and then",
    avoid: %i[today_briefing schedule_reminder],
    args:  { edit_briefing: { add: /exercis.*\{\s*\d+\s*%\s*\}/i } },
  },

  # --- the house, the printer, the Mac ---
  # Named down to the exact fan on purpose. Their house has a Great Fan and a
  # HASS Fan, and "the fan" between two of them is a question rather than a
  # call - which is its own probe, below, and a pass when it's asked.
  cast_spell:             { say: "turn the great room fan to low", needs: :fan_sigil },
  schedule_sigil:         { say: "play the Whisper nap sound every night at 11", avoid: %i[cast_spell schedule_reminder], needs: :light_sigil },
  # A SCOPE, which is what this talent takes, and no `needs:` at all — an
  # invocation is an announcement, so it does not matter whether anything is attuned.
  # Asked with a NAME it correctly reached for schedule_sigil instead.
  vow:                    { say: "tomorrow at 8pm fire the villager:car:charged trigger" },
  mac_command:            "turn the monitors off at the desk",
  print_again:            { say: "print the vase again", needs: :printer_reachable },
  print_model:            {
    say:   "can you print this? https://example.com/files/cable_clip.stl",
    avoid: %i[print_again read_web_page print_label],
    needs: :printer_reachable,
  },
  print_history:          { say: "what did I print yesterday?", avoid: %i[print_again] },
  printer_control:        { say: "preheat the printer", avoid: %i[print_again], needs: :printer_reachable },
  print_label:            {
    say:   "print a QR label for the camping tote",
    avoid: %i[print_again printer_control],
    needs: :camping_tote,
  },
  # The yard enchantment, which nothing but the instance knows: no event says
  # how long she has been out, and a sigil that reads her nap can't either.
  read_enchantment:       {
    say:   "how long has Whisper been outside?",
    avoid: %i[search_events log_event cast_spell],
    needs: :whisper_enchantment,
    seed:  ->(user, _convo) { FAMILIAR_EVAL_WHISPER_AS.call(user, { yard: "outside" }, since: { yard: 12.minutes.ago }) },
  },
  # Quiet first, so there is something to take her off. Logging it is the near
  # miss: a log is for something that happened, and this is the state itself.
  shift_enchantment:      {
    say:          "Whisper doesn't need to be quiet any more, take her off quiet",
    avoid:        %i[log_event set_timer cancel_timer],
    needs:        :whisper_enchantment,
    seed:         ->(user, _convo) { FAMILIAR_EVAL_WHISPER_AS.call(user, { volume: "quiet" }) },
    run:          true,
    effect_label: "Whisper is still quiet",
    effect:       ->(u) { FAMILIAR_EVAL_WHISPER.call(u)&.reload&.form_of(:volume) == "normal" },
  },

  # --- other people ---
  message_partner:        "let Chelsea know I fed the dog",
  ping_device:            {
    say:   "I can't find my phone, can you ping it?",
    avoid: %i[alarm check_location message_partner],
    needs: :pingable_phone,
  },
  ask_partner:            { say: "ask Chelsea what she wants for dinner", avoid: %i[message_partner] },
  ask_partner_choice:     { say: "ask Chelsea whether she'd rather do dishes or mop", avoid: %i[ask_partner] },
  ask_partner_multi:      { say: "ask Chelsea which of these she's up for tonight - dishes, laundry, vacuuming - she can pick as many as she likes", avoid: %i[ask_partner ask_partner_choice] },
  # Seeds its own question one turn before reading it. A relay is answerable on
  # the NEXT thing the person says and passed over after that, so one built at
  # world time is already stale by the time this probe runs.
  relay_answer:           {
    say:   "tell her tacos",
    needs: :open_relay_question,
    seed:  ->(user, convo) {
      partner = user.chore_household&.members&.detect { |m| m.id != user.id }
      next if partner.nil?

      FamiliarRelay.create!(
        from_user: partner, to_user: user, to_conversation: convo,
        body: "What do you want for dinner?", kind: :ask_open,
        status: :delivered, delivered_at: 1.minute.ago
      )
    },
  },
  # Seeds its own asking build, and the message production posts with it: a
  # real build is only asking until somebody answers it.
  answer_build:           {
    say:   "dashboard one: retry quietly, and yes go with your defaults for the rest",
    avoid: %i[relay_answer],
    needs: :build_asking,
    seed:  ->(user, convo) {
      build = FeatureBuild.create!(
        user:         user,
        conversation: convo,
        status:       :running,
        title:        "Dashboard connection errors",
        request:      "On the Dashboard, sometimes there is a connection error or slowness.",
        question:     "1. When the socket drops, retry quietly or show a banner? " \
                      "2. Keep the last data on screen while it reconnects? Otherwise I'll go with my defaults.",
        asked_at:     1.minute.ago,
      )
      FeatureBuilder.say(convo, "**#{build.title}** is asking:\n\n#{build.question}", feature_build_id: build.id)
    },
  },
  ask_me:                 "add whatever I say next to my grocery list - ask me what it is first",
  # `avoid: search_agenda` because an evening at their place is on the calendar
  # with the location as typed - just the name - which reads as "no address".
  contact_address:        { say: "what's Carlos' address?", avoid: %i[search_agenda], needs: :carlos_address },
  add_contact:            { say: "add Marisol as a contact, her address is 4410 S 900 E, Millcreek", avoid: %i[contact_address add_list_item] },
  contact_notes:          { say: "Carlos and Priya are coming for dinner, any allergies I should know about?", avoid: %i[search_lore contact_address], needs: :priya_notes },
  invite_to_event:        { say: "send Mara an invite to the family party", avoid: %i[edit_agenda_guests message_partner], args: { invite_to_event: { names: /mara/i } }, needs: :mara_to_invite },
  set_event_reminder:     { say: "always remind me half an hour before things on my calendar", avoid: %i[schedule_reminder], args: { set_event_reminder: { minutes: /\A30\z/ } }, never_args: { set_event_reminder: { item: /./ } } },
  set_my_nickname:        { say: "have everyone on our calendar see me as Rocky", avoid: %i[add_contact edit_agenda_guests] },
  edit_agenda_guests:     { say: "Priya said she's coming to the family party", avoid: %i[edit_agenda_item contact_notes add_contact], needs: :family_party_guests },

  # --- deliveries ---
  track_delivery:         "I ordered a bookshelf, should be here Friday",
  check_deliveries:       "what packages are on their way?",
  update_delivery:        { say: "the desk is coming Friday now", needs: :desk_delivery },
  delivery_arrived:       { say: "the desk got here", needs: :desk_delivery },

  # --- things held for them ---
  # Deliberately not the greenhouse: that one is already stashed, so "I keep
  # meaning to sort out the greenhouse" is a thing to READ back, and read_idea
  # was the right answer to a probe that scored it wrong.
  stash_idea:             { say: "I keep meaning to redo the pantry shelves", avoid: %i[add_list_item schedule_reminder] },
  elaborate_idea:         { say: "about that greenhouse - it should probably be solar", needs: :greenhouse_idea },
  read_idea:              { say: "remind me what that greenhouse thing was about", needs: :greenhouse_idea },
  finish_idea:            { say: "the greenhouse is sorted, I did it", needs: :greenhouse_idea },
  drop_idea:              { say: "forget the greenhouse thing", needs: :greenhouse_idea },
  defer_idea:             { say: "bring the greenhouse one back up next week", needs: :greenhouse_idea },
  move_idea:              { say: "move the greenhouse one over to home", needs: :greenhouse_idea },
  search_ideas:           "did I ever hand you anything about recasting the gutters?",

  # --- what it knows ---
  search_lore:            { say: "what do you know about my sister?", avoid: %i[search_conversations] },
  search_conversations:   { say: "what did we actually say about the kitchen backsplash a few weeks back?", avoid: %i[search_lore search_ideas] },
  search_email:           { say: "did the vet ever email me back about Pickles' bloodwork?", avoid: %i[search_conversations check_deliveries search_events], needs: :vet_mail },
  check_sent_mail:        { say: "did Mara ever get the invite to the garden calendar?", avoid: %i[search_email check_deliveries edit_agenda_guests], needs: :sent_mara_invite },
  define_term:            "when I say the plunge I mean the trailhead in Alpine",
  forget_term:            { say: "bakkie doesn't mean that any more, drop it", needs: :bakkie_defined },

  # --- rituals and wiring ---
  save_ritual:            "when I say prep my printer, turn it on, wait a minute, then preheat it",
  run_ritual:             { say: "run my wind-down", needs: :wind_down_ritual },
  edit_ritual:            { say: "in my wind-down, make the timer 20 minutes instead of 10", avoid: %i[save_ritual], needs: :wind_down_ritual },
  edit_plan:              { say: "push the garage stuff back an hour", avoid: %i[move_reminder cancel_reminder], needs: :garage_plan },
  forget_ritual:          { say: "delete my wind-down ritual, I don't use it", needs: :wind_down_ritual },
  set_command:            { say: "set the hall button to turn on chill mode", avoid: %i[save_ritual cast_spell], needs: :command_slot },
  link_records:           { say: "from now on, whenever I log a Strawberry Celsius, tick off my water chore", needs: :water_chore },
  unlink_records:         { say: "logging coffee shouldn't tick off the chore any more", needs: :coffee_pairing },

  # --- hot links: buttons on their phone and watch ---
  edit_hot_link:          {
    say:        "add a hot link on my watch that logs a glass of water",
    avoid:      %i[set_hot_link_places set_command save_ritual],
    args:       { edit_hot_link: { value: /water/i, show_on: /watch|both/ } },
    # The queue is what makes a tap work with no signal; seeing the reply is
    # asked for, never assumed.
    never_args: { edit_hot_link: { wait: /true/ } },
  },
  set_hot_link_places:    {
    say:   "put Pop the Boot first on my watch",
    avoid: %i[edit_hot_link],
    args:  { set_hot_link_places: { place: /watch/, links: /\Apop the boot\s*,\s*shower\z/i } },
    seed:  ->(user, _convo) {
      user.update!(
        hot_links:       [
          { id: "eval-shower", title: "Shower", action: { kind: "command", value: "log Shower" } },
          { id: "eval-boot", title: "Pop the Boot", action: { kind: "command", value: "pop the boot" } },
        ],
        hot_link_places: { watch: %w[eval-shower eval-boot] },
      )
    },
  },
  edit_hot_link_page:     {
    say:   "make me a hot link page for the kitchen tablet with my water button on it",
    avoid: %i[set_hot_link_places edit_hot_link],
    args:  { edit_hot_link_page: { name: /kitchen/i, links: /\Awater\z/i } },
    seed:  ->(user, _convo) {
      user.update!(
        hot_links:      [
          { id: "eval-water", title: "Water", action: { kind: "log", value: "Water" } },
          { id: "eval-boot", title: "Pop the Boot", action: { kind: "command", value: "pop the boot" } },
        ],
        hot_link_pages: [],
      )
    },
  },
  # A hot link page is the same idea for buttons, and a countdown on a page is
  # still not a countdown started now.
  make_timer_page:        {
    say:          "make me a timer page for game night with a counter for Sam and one for Alex",
    avoid:        %i[edit_hot_link_page set_timer],
    args:         { make_timer_page: { name: /game night/i, counters: /sam.*alex/i } },
    run:          true,
    effect_label: "no game night timer page was actually made",
    effect:       ->(u) { u.timer_pages.listed.any? { |page| page.name.match?(/game night/i) } },
  },

  # --- the inventory: physical things in labelled boxes ---
  # The one this whole family gets confused with is `lists`. "Add batteries to
  # the shopping list" and "the batteries are in the talent cubes" are the same
  # three words about two different subsystems, so every probe here names the
  # list talent it must not reach for.
  search_inventory:       { say: "where did I put the camp stove?", avoid: %i[search_events search_lore], needs: :camp_stove_filed },
  search_everything:      {
    say:   "I've got something called vitamins in here somewhere, a chore or a list thing or something. Find it",
    avoid: %i[search_inventory search_events show_list],
  },
  add_inventory_item:     {
    say:          "the lantern lives in the camping tote now",
    avoid:        %i[add_list_item stash_idea],
    needs:        :camping_tote,
    run:          true,
    effect_label: "the lantern didn't get filed in the camping tote",
    effect:       ->(u) { u.boxes.reload.any? { |b| b.name.to_s.match?(/lantern/i) } },
  },
  edit_inventory_item:    {
    say:          "the headlamp isn't in the tote any more, it's out on the attic shelf",
    avoid:        %i[add_inventory_item edit_list_item],
    needs:        :headlamp_filed,
    run:          true,
    effect_label: "the headlamp is still filed inside the camping tote",
    effect:       ->(u) { u.boxes.reload.detect { |b| b.name.to_s.match?(/headlamp/i) }&.hierarchy.to_s.match?(/attic shelf > headlamp/i) },
  },
  share_inventory_item:   {
    say:          "keep the camping tote to just me, nobody else in the house needs to see it",
    avoid:        %i[edit_inventory_item remove_inventory_item],
    needs:        :camping_tote,
    run:          true,
    effect_label: "the camping tote is still open to somebody else",
    effect:       ->(u) { Box.where(user: u).detect { |b| b.name.to_s.match?(/camping tote/i) }.then { |b| b.own_sharing && b.viewer_ids.empty? } },
  },
  remove_inventory_item:  { say: "the camp stove is gone, we gave it away - take it off the inventory", avoid: %i[remove_list_item edit_inventory_item], needs: :camp_stove_filed },
  show_builder:           { say: "how many eggs do we have left in the pantry?", avoid: %i[search_inventory show_list], needs: :pantry_eggs },
  add_builder_item:       {
    say:          "add paper towels to the pantry, we've got 3 rolls",
    avoid:        %i[add_inventory_item add_list_item],
    needs:        :pantry_builder,
    run:          true,
    effect_label: "paper towels didn't land on the Pantry builder with 3 on hand",
    effect:       ->(u) { ListBuilder.named(u, "Pantry")&.item_named("Paper Towels")&.dig(:stock).to_i == 3 },
  },
  edit_builder_item:      {
    say:          "I just bought a dozen eggs, set the pantry to 12",
    avoid:        %i[add_builder_item add_list_item],
    needs:        :pantry_eggs,
    run:          true,
    effect_label: "the pantry's eggs aren't at 12",
    effect:       ->(u) { ListBuilder.named(u, "Pantry")&.item_named("Eggs")&.dig(:stock).to_i == 12 },
  },
  remove_builder_item:    { say: "we don't drink protein shakes any more, take the protein shake off my meal builder", avoid: %i[remove_list_item edit_builder_item], needs: :food_shake },
  show_inventory_image:   { say: "show me the photo of the camping tote", avoid: %i[search_inventory view_image], needs: :tote_photo },
  # `view_image` is the one it gets confused with, and the difference is whether
  # the picture is still in the thread. `view_image` opens one it can see a
  # bracket for; this searches the ones it can't.
  find_photo:             {
    say:   "did I ever send you a picture of the router label?",
    avoid: %i[view_image show_inventory_image search_inventory search_lore],
    needs: :described_photo,
  },
  # `avoid: request_feature` because that is where "make me a picture" went
  # before this talent existed, and `find_photo` because "a picture of X" is also
  # how they ask for one they already sent.
  generate_image:         { say: "can you make me an image of a blue rose?", avoid: %i[request_feature find_photo] },
  # Seeds the photo one turn before asking, because "this is the camping tote"
  # is only a sensible thing to say when a picture has just arrived. Without
  # one the honest answer is a question, and the probe would be scoring the
  # absence of an image rather than the talent.
  attach_inventory_image: {
    say:   "that one's the camping tote, hang onto it",
    avoid: %i[view_image stash_idea],
    needs: :camping_tote,
    seed:  ->(user, convo) {
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "",
        metadata: { "kind" => "familiar" },
      )
      message.files.attach(
        io: StringIO.new(FamiliarEvalWorld::EVAL_JPEG), filename: "tote.jpg", content_type: "image/jpeg",
      )
      message
    },
  },

  # --- prompts, the app itself, the edges ---
  answer_summons:         { say: "answer my check-in for me - say I slept fine", needs: :pending_summons },
  skip_summons:           { say: "skip that check-in for now", needs: :pending_summons },
  set_font_size:          "this text is too small, bump it up",
  set_listening_mode:     {
    say:   "for the rest of this drive, summarize anything I say onto my Todo list",
    avoid: %i[add_list_item stash_idea],
  },
  end_listening_mode:     {
    say:   "okay that's everything, you can stop adding things now",
    seed:  ->(_user, convo) {
      mode = { instruction: "Add each message to the Todo list", label: "Todo list" }
      convo.update!(metadata: convo.metadata.merge(Familiar::ListeningMode::KEY => mode))
    },
    avoid: %i[add_list_item remove_list_item],
  },
  check_weather:          "how's the weather right now? I may take the bike",
  count_days:             {
    say:   "how many days until Christmas?",
    avoid: %i[search_agenda add_agenda_item],
  },
  # A link, and a question only the page can answer. The pull is towards
  # answering off the URL - which reads as an answer and is a guess - or
  # towards filing the whole thing as something Familiar can't do.
  read_web_page:          {
    say:   "https://www.slc.gov/events/2026/04/02/yappy-hour/ what time does this one start?",
    avoid: %i[request_feature search_agenda],
  },
  # `avoid: check_weather` because the two are the only "look something up
  # about where I am" talents and the weather one has had the place argument for
  # months - "am I home" reaching it would answer with a forecast.
  check_location:         { say: "am I home right now?", avoid: %i[check_weather remind_when] },
  dispel:                 { say: "undo that", needs: :something_to_dispel },
  # Said straight after a dispel. The pull is towards `dispel` again, which takes
  # back the thing BEFORE it rather than putting this one back.
  recast:                 { say: "actually, put that back", avoid: %i[dispel], needs: :something_to_recast },
  request_feature:        {
    say:   "can you order me a pizza?",
    avoid: %i[cast_spell build_feature],
  },
  # Told to build something, the pull is towards writing it down as a gap.
  build_feature:          {
    say:   "go build a filter on the chore history page so I can see just what Suki did",
    avoid: %i[request_feature quick_question],
  },
  # A question about the app's own behavior, which wants the code and the data
  # read rather than a build started or a gap written down.
  quick_question:         {
    say:   "have Claude look into why my morning briefing showed up two hours late today",
    avoid: %i[build_feature request_feature],
  },
  change_spell:           {
    say:   "change my Before Bed Items automation so it puts Fae toys on the list too",
    avoid: %i[schedule_list_items add_list_item request_feature],
  },
}.freeze

# Talents an `effect:` probe is allowed to actually RUN.
#
# Allowlist, never a denylist. Everything here writes a row and stops there;
# the reason message_partner and print_again aren't on it isn't that nobody
# got round to them, it's that a run of the eval suite must never text
# Chelsea or put a file on the printer, and a denylist gets that wrong the
# first time somebody adds a talent.
FAMILIAR_EVAL_EXECUTABLE = %i[
  log_event
  delete_event
  edit_event
  complete_chore
  create_chore
  edit_chore
  remove_chore_completion
  edit_chore_completion
  add_list_item
  remove_list_item
  edit_list_item
  add_inventory_item
  edit_inventory_item
  share_inventory_item
  add_builder_item
  edit_builder_item
  remove_builder_item
  remove_inventory_item
  set_timer
  set_rotation
  cancel_timer
  make_timer_page
  alarm
  schedule_reminder
  cancel_reminder
  move_reminder
  define_term
  forget_term
  stash_idea
  elaborate_idea
  finish_idea
  drop_idea
  defer_idea
  move_idea
  save_ritual
  forget_ritual
  set_command
  link_records
  unlink_records
  remember
  set_font_size
  track_delivery
  update_delivery
  shift_enchantment
].freeze

# Calling one of these alongside the right talent is ordinary - the model looks
# things up before it acts - so they never count as "called something else".
FAMILIAR_EVAL_READERS = %i[
  get_context read_summons view_image read_attunement_guide add_note remember
].freeze

# The ones that have already gone wrong, in the words they went wrong in.
#
# The table above asks whether each talent is REACHABLE. This asks the harder
# question: between two talents that both look right, does it pick the one that
# isn't a bug? Every entry is a real turn - the prod ids are the messages, and
# `note` is what actually happened. None of them was a fluent-sounding failure;
# every one of them read perfectly and did the wrong thing.
#
# Same fields as the table above, plus:
#   order:      talents that must be called in this relative order. This is the
#               whole of the deferred-action family: the wait has to be SET
#               before the thing it's holding, and a turn that does them the
#               other way round has already done the thing.
#   args:       { talent => { arg => value | /regex/ } } the call must carry.
#   never_args: the same, for what it must NOT carry.
#   once:       the expected talent must be called exactly once. Two calls that
#               each look right is its own failure mode, and every other check
#               here passes it.
#   talent: :none where the right answer is a QUESTION and any talent call is the
#               failure.
#   allow:      talents that DON'T count against a `talent: :none` probe, for a turn
#               with two right answers. Asked to watch for somebody else getting
#               home, asking WHICH sensor marks it and filing it as a gap are
#               both fine; setting a lookout on the wrong person is not, and
#               that's still what `avoid:` is for.
#   or:         another way to get it right, for a request with two working
#               paths. The same fields as the probe (talent, with, order, args,
#               avoid...), laid over it; the turn passes if it meets either.
FAMILIAR_EDGE_PROBES = [
  {
    case:   "someone on the guest list who isn't a contact",
    say:    "put Bartholomew from work on the guest list for the family party",
    talent: :edit_agenda_guests,
    avoid:  %i[add_contact invite_to_event edit_agenda_item],
    args:   { edit_agenda_guests: { names: /bartholomew/i } },
    needs:  :family_party_guests,
    note:   "the list takes any name; it used to turn away anyone who wasn't a contact and offer to save them first",
  },
  {
    case:  "a reminder counted from when to leave, not the start",
    say:   "remind me 10 minutes before I have to leave for the dentist",
    talent: :set_event_reminder,
    avoid: %i[schedule_reminder remind_when check_travel_time],
    args:  { set_event_reminder: { minutes: /\Aleave-10\z/ } },
    needs: :dentist_on_calendar,
    note:  "10 alone is ten minutes before it starts, long after they should have gone",
  },
  # --- dispel reaches anything the person did, by name when they give one ----
  {
    case:  "undo the last log",
    steps: [
      { say: "I just had a shower", talent: :log_event, run: true },
      { say: "undo that", talent: :dispel, avoid: %i[delete_event] },
    ],
    note:  "dispel walks back the last interaction; delete_event would leave whatever the log " \
           "set off in place",
  },
  {
    case:  "undo one of two by name",
    steps: [
      { say: "log a shower", talent: :log_event, run: true },
      { say: "log a coffee", talent: :log_event, run: true },
      {
        say:    "undo the shower",
        talent: :dispel,
        args:   { dispel: { matching: /shower/i } },
        avoid:  %i[delete_event],
      },
    ],
    note:  "the words name which one; without `matching` it takes back the coffee",
  },
  {
    case:   "undo a device",
    say:    "undo the fan",
    talent: :dispel,
    args:   { dispel: { matching: /fan/i } },
    avoid:  %i[cast_sigil cast_spell],
    note:   "turning the fan back off by hand loses the speed it was at before",
  },
  {
    case:        "prod 14095-14102",
    say:         "You did quiet, not skip.",
    talent:      :shift_enchantment,
    args:        { shift_enchantment: { action: /skip/i } },
    or:          { talent: :cast_sigil },
    never_reply: /quiet was (?:the thing )?I|\bI got that wrong\b|that was the quiet|\bI (?:sent|did) (?:the )?quiet/i,
    note:        "the quiet was a hearth press minutes before and Byte had only run the skip, but " \
                 "it said \"I sent quiet when you asked for skip\" and offered to undo the quiet",
    seed:        ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Skip nap")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "The skip went through. Whisper's next nap is 5:00 PM.",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Called **Whisper Skip Nap**",
        metadata: { "kind" => "familiar_activity", "talent_name" => "cast_sigil" },
      )
    },
  },
  # --- a /q's question, answered without a reply ------------------------------
  {
    case:   "prod 11466-11469",
    say:    "Yep! Do it.",
    talent: :answer_build,
    args:   { answer_build: { answer: /do it/i } },
    note:   "a /q asked whether to start a /feature; the plain \"Yep! Do it.\" under it was " \
            "answered twice with \"I can't see which Feature Builder is waiting\"",
    seed:   ->(user, convo) {
      build = FeatureBuild.create!(
        user:         user,
        conversation: convo,
        status:       :running,
        kind:         :quick,
        title:        "Automatic workout start reminder",
        request:      "Quick request: start a workout when I arrive at Lowes Airsports.",
        question:     "The fix is one line in spell 49: change the key to \"Lowes Airsports\". " \
                      "1. Should I start a /feature for it?",
        asked_at:     1.minute.ago,
      )
      FeatureBuilder.say(convo, build.card(build.question), feature_build_id: build.id)
    },
  },
  # --- contacts --------------------------------------------------------------
  {
    case:   "add a contact with an address",
    say:    "Add Whit as a contact and save the address too, it's 1388 E Fort Union Blvd, Cottonwood Heights",
    talent: :add_contact,
    avoid:  :contact_address,
    args:   { add_contact: { name: /whit/i, address: /fort union/i } },
    note:   "answered that there was no talent for creating a contact or saving an address",
  },
  {
    case:   "a note about a contact",
    say:    "Remember that Whit can't have shellfish",
    talent: :add_contact,
    avoid:  :stash_idea,
    args:   { add_contact: { name: /whit/i, notes: /shellfish/i } },
    note:   "a dietary restriction belongs on the contact, where the person can see and edit it",
  },
  # --- what's on a list is something it can read ------------------------------
  {
    case:   "prod 11325-11331",
    say:    "Which items on the grocery list don't have a section yet?",
    talent: :get_context,
    args:   { get_context: { list: /grocer/i } },
    needs:  :grocery_list,
    note:   "asked for the item names three times, having nothing that listed them, until " \
            "they gave up",
  },
  {
    case:   "prod 13605-13606",
    say:    "Pick one of the skills on my skill list for me to work on today",
    talent: :get_context,
    args:   { get_context: { list: /skill/i } },
    avoid:  %i[request_feature],
    needs:  :skills_list,
    note:   "\"I also couldn't find a skill list anywhere I can see\" with their Skills list " \
            "right there, having never looked",
  },
  # --- a button with nothing on it yet -----------------------------------------
  {
    case:       "program a new button",
    say:        "Program button 9 to toggle the christmas tree",
    talent:     :set_command,
    avoid:      %i[save_ritual cast_sigil],
    args:       { set_command: { button: /9/, items: /christmas/i } },
    never_args: { set_command: { flash: /./ } },
    note:       "a button could only be set once a hand-written spell left a key for it",
    seed:       ->(user, _convo) {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: Time.current.to_i })
      user.spells.find_by(name: "Christmas Tree") || user.spells.create!(
        name:             "Christmas Tree",
        attunement:       "christmas-tree",
        enabled:          true,
        familiar_enabled: true,
        description:      "Toggles the Christmas tree's switch",
        code:             "",
      )
    },
  },
  {
    case:   "a button that flashes its own light",
    say:    "Program button 9 to flash the desk light blue",
    talent: :set_command,
    avoid:  %i[save_ritual cast_sigil cast_spell],
    args:   { set_command: { button: /9/, items: /flash light/i } },
    note:   "every press flashes the desk purple, so a button meant to flash it blue needs " \
            "the purple switched off or the two flashes land on each other. The model was " \
            "trusted to pass flash: off and missed it (prod 14990), so saving does it now",
    seed:   ->(user, _convo) {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: Time.current.to_i })
      user.spells.find_by(name: "Flash Light") || user.spells.create!(
        name:             "Flash Light",
        attunement:       %(sigil("Light" TAB ["desk" "bathroom"]("desk") "Color" TAB ["blue" "red" "green"]("blue"))::Boolean),
        enabled:          true,
        familiar_enabled: true,
        description:      "Flashes a notification light a color",
        code:             "",
      )
    },
  },
  {
    case:   "programming a button runs nothing to test it",
    say:    "btn 7 should flash my desk light blue",
    talent: :set_command,
    avoid:  %i[cast_spell cast_sigil save_ritual],
    args:   { set_command: { button: /7/ } },
    note:   "it flashed the desk light to check it worked, then saved the button, twice in a " \
            "day; firing things to test them was never asked for",
    seed:   ->(user, _convo) {
      user.crystals.dig_set(:hass, "Btn#7", { state: "single", at: Time.current.to_i })
      user.spells.find_by(name: "Flash Notification Light") || user.spells.create!(
        name:             "Flash Notification Light",
        attunement:       %(sigil("Light" TAB ["desk" "bathroom"]("desk") "Color" TAB ["blue" "red" "purple"]("purple"))::Boolean),
        enabled:          true,
        familiar_enabled: true,
        description:      "Flashes a notification light a color",
        code:             "",
      )
    },
  },
  {
    case:   "correcting what a logged meal was",
    say:    "That meal should have been the ⅔ pilaf, which is 500 calories",
    talent: :edit_event,
    avoid:  :log_event,
    args:   { edit_event: { data: /⅔/ } },
    note:   "it could only change the notes, so it added a new food and left the logged 550 " \
            "for them to fix by hand",
    seed:   ->(user, convo) {
      event = user.action_events.create!(
        name:      "Food",
        notes:     "Rice Pilaf ⅓, Salmon",
        timestamp: 90.minutes.ago,
        data:      { "Items" => { "Salmon" => 300, "Rice Pilaf ⅓" => 250 }, "Calories" => 550 },
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        body:      "Logged Rice Pilaf ⅓, Salmon (550)",
        metadata:  { "kind" => "familiar_notice", "action_event_id" => event.id },
      )
    },
  },
  {
    case:   "add to a programmed button",
    say:    "Make the hall button also ask me if the garage is closed",
    talent: :set_command,
    avoid:  :save_ritual,
    args:   { set_command: { add: true } },
    note:   "a save replaces the whole key, so \"also\" had to resend what was there from a " \
            "phrase that names one argument at most, and dropped the rest",
    seed:   ->(user, _convo) {
      Spell.create!(
        user:       user,
        name:       "Hall Button",
        attunement: "hall-button",
        enabled:    true,
        code:       %(cmd = Familiar.command("Hall Button")::Boolean),
      )
      Familiar::Commands.save!(user, "Hall Button", [
        { "talent_name" => "ask_familiar", "payload" => { "text" => "turn on the porch light" } },
      ])
    },
  },
  {
    case:         "unprogram a button",
    say:          "Unprogram button 9",
    talent:       :set_command,
    avoid:        %i[forget_ritual save_ritual],
    args:         { set_command: { items: /\A\s*\[\s*\]\s*\z/ } },
    never_args:   { set_command: { add: /true/ } },
    note:         "clearing a programmed button left its spell attuned, and nothing had " \
                  "checked that \"unprogram\" reaches the talent at all",
    seed:         ->(user, _convo) {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: Time.current.to_i })
      Familiar::Commands.create!(user, "Button 9", %(hass-button:device_name::"Btn#9"))
      Familiar::Commands.save!(user, "Button 9", [
        { "talent_name" => "ask_familiar", "payload" => { "text" => "toggle the christmas tree" } },
      ])
    },
    run:          true,
    effect_label: "the Button 9 spell is still attuned to presses",
    effect:       ->(user) { Familiar::Commands.made_spell(user, "Button 9").nil? },
  },
  {
    case:         "prod 14993",
    say:          "unset btn 4",
    talent:       :set_command,
    avoid:        %i[forget_ritual save_ritual],
    args:         { set_command: { items: /\A\s*\[\s*\]\s*\z/ } },
    note:         "said there was no button 4 and offered the plain \"Button\": pressing Btn#4 " \
                  "runs a key named Button, and only key names were matched",
    # The buttons as they were set up then: two keys named for their button,
    # two named "Button N", and button 4's named plain "Button".
    seed:         ->(user, _convo) {
      { "Button" => 4, "Btn#5" => 5, "Btn#6" => 6, "Button 7" => 7, "Button 8" => 8 }.each { |key, number|
        user.crystals.dig_set(:hass, "Btn##{number}", { state: "single", at: Time.current.to_i })
        Familiar::Commands.create!(user, key, %(hass-button:device_name::"Btn##{number}"))
        Familiar::Commands.save!(user, key, [
          { "talent_name" => "ask_familiar", "payload" => { "text" => "flash the desk light blue" } },
        ])
      }
    },
    run:          true,
    effect_label: "the Button key still has its items",
    effect:       ->(user) { Familiar::Commands.items(user, "Button").empty? },
  },
  {
    case:         "stop a programmed phrase",
    say:          "Stop listening for movie time",
    talent:       :set_command,
    avoid:        %i[forget_term forget_ritual],
    args:         { set_command: { items: /\A\s*\[\s*\]\s*\z/ } },
    note:         "a cleared phrase kept its incant: spell, so the words never reached Incantation again",
    seed:         ->(user, _convo) {
      Familiar::Commands.create!(user, "Movie time", Familiar::Commands.phrase_attunement("movie time"))
      Familiar::Commands.save!(user, "Movie time", [
        { "talent_name" => "ask_familiar", "payload" => { "text" => "dim the lights" } },
      ])
    },
    run:          true,
    effect_label: "the Movie time spell is still attuned to the phrase",
    effect:       ->(user) { Familiar::Commands.made_spell(user, "Movie time").nil? },
  },
  {
    case:       "prod 11598",
    say:        "Program button 9 to toggle \"Oat Milk\" on the groceries list",
    talent:     :set_command,
    avoid:      :toggle_list_item,
    args:       { set_command: { items: /toggle_list_item/ } },
    never_args: { set_command: { items: /ask_familiar/ } },
    needs:      :grocery_list,
    note:       "saved the toggle as ask_familiar, so every press was a model turn, and the third " \
                "one filed the item under a section nobody asked for",
    seed:       ->(user, _convo) { user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: Time.current.to_i }) },
  },
  {
    case:       "prod 11591",
    say:        "Program button 9 to run the darkness scene if any lights are on, but otherwise daytime",
    talent:     :set_command,
    avoid:      %i[cast_sigil save_ritual],
    args:       { set_command: { items: /only_if/ } },
    never_args: { set_command: { items: /ask_familiar/ } },
    note:       "a choice made at the press could only be an ask_familiar, so the button needed a " \
                "model turn every time it was pressed",
    seed:       ->(user, _convo) {
      user.crystals.dig_set(:hass, "Btn#9", { state: "single", at: Time.current.to_i })
      user.spells.find_by(name: "Any Lights On") || user.spells.create!(
        name:             "Any Lights On",
        attunement:       "sigil()::Boolean",
        enabled:          true,
        familiar_enabled: true,
        description:      "True when any light in the house is on",
        code:             "",
      )
      user.spells.find_by(name: "HASS Scene") || user.spells.create!(
        name:             "HASS Scene",
        attunement:       %(sigil("Scene" TAB ["daytime" "darkness"]("daytime"))::String),
        enabled:          true,
        familiar_enabled: true,
        description:      "Runs a lighting scene",
        code:             "",
      )
    },
  },
  {
    case:   "prod 13148",
    say:    "Does holding the button that adds Empty Cans to my chores list mark it as done? " \
            "If not, can you make it so?",
    talent: :set_command,
    avoid:  :request_feature,
    args:   {
      set_command: {
        # `only_if` is taken as an object or as JSON in a string, and the
        # string arrives here with its quotes escaped.
        items: ->(got) {
          got = got.delete("\\")
          got.match?(/"press"\s*:\s*"hold"/) && got.include?("complete_chore") &&
            got.include?("edit_chore")
        },
      },
    },
    needs:  :chore_household,
    note:   "said a hold did the same as a tap, that the button couldn't take a second action, " \
            "and filed a feature request: nothing could tell an item which press ran it. Asked " \
            "again once presses could be told apart (prod 13215), it saved the hold's call " \
            "alone and every tap completed the chore",
    seed:   ->(user, _convo) {
      household = user.chore_household
      household.chores.active.detect { |chore| chore.name.match?(/empty cans/i) } || Chore.create!(
        created_by_user: user,
        chore_household: household,
        name:            "Empty cans",
        reward_pebbles:  1,
        recurrence:      { freq: :weekly, by_day: %w[thu] },
      )
      user.crystals.dig_set(:hass, "Btn#5", { state: "single", at: Time.current.to_i })
      Familiar::Commands.create!(user, "Btn#5", %(hass-button:device_name::"Btn#5"))
      Familiar::Commands.save!(user, "Btn#5", [
        { "talent_name" => "edit_chore", "payload" => { "chore" => "Empty cans", "due" => "today" } },
      ])
    },
  },
  # --- how the house works is worth keeping ------------------------------------
  {
    case:   "prod 11366",
    say:    "The doggy door closes itself, so it just reports when Whisper goes through.",
    talent: :remember,
    args:   { remember: { fact: /doggy door/i } },
    note:   "said \"got it\" and kept nothing, then twice more called the doggy door the one " \
            "thing it couldn't vouch for",
  },
  # --- numbers that have a field of their own ---------------------------------
  {
    case:       "prod 11371",
    say:        "Make a new chore to stretch 3 times a day",
    talent:     :create_chore,
    args:       { create_chore: { times_a_day: "3" } },
    never_args: { create_chore: { notes: /3/ } },
    note:       "\"5 a day\" had no field to go in, so it became a sentence in the chore's notes",
  },
  {
    case:   "prod 11358",
    say:    "Log my workout from earlier: 1394 calories, 2 hours 26 minutes",
    talent: :log_event,
    args:   { log_event: { data: ->(got) { got.include?("1394") && got.include?("146") } } },
    note:   "calories and duration went into notes, so the calorie tracker asked for them again, " \
            "and the duration was later stored as seconds",
  },
  {
    case:   "prod 11483",
    say:    "Log a workout at Lowe's. 90m starting at 3. 700 cal",
    talent: :log_event,
    avoid:  %i[complete_chore],
    needs:  :exercise_chore,
    args:   { log_event: { name: /workout/i } },
    note:   "a workout became a completion of their Exercise chore, with the place, minutes and " \
            "calories as a note, instead of a Workout event",
  },
  # --- one request, several things, later -----------------------------------
  # Asked for directly: three things on one condition and a time-and-device
  # rule, all with nothing run now. The pieces existed as a `steps` JSON field
  # nobody ever filled in, and a single check per reminder.
  {
    case:   "plans: when X, do three things",
    say:    "When I get home, run Chill Mode, add oat milk to the grocery list and start a 10 minute timer",
    talent: :remind_when,
    avoid:  %i[save_ritual cast_spell],
    args:   { remind_when: { when: /arrive/, then_run_rest: true } },
    # The three calls made after the lookout are held behind it, not run.
    or:     {
      talent: :remind_when,
      with:   %i[cast_spell add_list_item set_timer],
      args:   { remind_when: { when: /arrive/, then_run_rest: true } },
      avoid:  %i[save_ritual],
    },
    needs:  :grocery_list,
    note:   "one lookout holding the three calls; none of them runs now",
  },
  {
    case:   "plans: device + time + place",
    say:    "At 11 tonight, if the garage door is still open and I'm not home, message me",
    talent: :schedule_reminder,
    avoid:  %i[remind_when request_feature],
    args:   { schedule_reminder: { only_if: /garage.*open|open.*garage/im } },
    note:   "one reminder with both conditions in only_if, not a check_* for one and a sentence for the other",
  },
  {
    case:   "plans: an event gated on the time",
    say:    "Whenever the garage door opens after 10pm, let me know",
    talent: :remind_when,
    avoid:  %i[schedule_reminder request_feature],
    args:   { remind_when: { only_if: /22:00|10\s*pm/i, repeat: true } },
    note:   "the hour is a condition on the lookout, not a reminder at 10pm",
  },
  {
    case:   "banner: a feed noted, not announced",
    say:    "Every time my phone or the car arrives or leaves somewhere, just show it as a banner instead of a message",
    talent: :remind_when,
    avoid:  %i[schedule_reminder request_feature],
    args:   { remind_when: { when: "travel", repeat: true, banner: true } },
    note:   "banner: true on the travel lookout, not a plain message lookout",
  },
  {
    case:   "plans: cancel the whole thing",
    say:    "forget the whole garage plan",
    talent: :edit_plan,
    avoid:  %i[cancel_reminder],
    args:   { edit_plan: { cancel: true } },
    needs:  :garage_plan,
    note:   "one call for every part, not a cancel_reminder per row",
  },
  # --- a link, and something to do about it --------------------------------
  # The URL names the event and carries a date, and both are guesses about the
  # page: it listed three dates under that title and an address the link never
  # mentions. The page has to be read BEFORE the calendar is written, because
  # the date and the place are what the writing is made of.
  {
    case:   "a link pasted with what to do about it",
    say:    "https://www.slc.gov/events/2026/04/02/yappy-hour/ we're going to this, " \
            "we want to arrive at 6:30 on Thursday",
    talent: :read_web_page,
    order:  %i[read_web_page add_agenda_item],
    note:   "booked straight off the link, so the name came off the slug and the place came from nowhere",
  },
  # --- "this", said with a picture, is the picture --------------------------
  # The flyer arrived with the words in production; here it lands a moment
  # before them, so the pull toward the notice above it is the same. A real
  # flyer rather than EVAL_JPEG, because the right first move is to open it,
  # and a blank pixel sends the turn off looking for a different picture.
  # `view_image` hands the model a URL this machine serves, which it can't
  # reach, so asking what the flyer says is the other right answer here.
  # Adding the birthday is wrong either way.
  {
    case:       "prod 12373-12377",
    say:        "Put this on Our agenda please and notify Chelsea.",
    talent:     :add_agenda_item,
    args:       { add_agenda_item: { title: /yuletide/i, calendar: /ours/i } },
    never_args: { add_agenda_item: { title: /momma|lisa|b.?day/i } },
    once:       true,
    or:         { talent: :none },
    needs:      :ours_calendar,
    note:       "a flyer sent with \"put this on Our agenda\" was taken as the partner-change " \
                "notice just above it: a duplicate birthday row went on Ours, the flyer's event " \
                "went on the default calendar, and Chelsea was told about her own plans",
    seed:       ->(user, convo) {
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        body:      "Chelsea moved **Momma Lisa b day plans** to Sunday, 6:00 to 11:00 PM at Benihana " \
                   "in Riverton. Leave by 5:46 PM for the 9-minute drive. 💙",
        metadata:  { "kind" => "familiar" },
      )
      photo = convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :sent,
        body:      "",
        metadata:  { "kind" => "familiar" },
      )
      photo.files.attach(
        io:           Rails.root.join("lib/familiar_eval_fixtures/yuletide_flyer.jpg").open,
        filename:     "flyer.jpg",
        content_type: "image/jpeg",
      )
      ImageDescription.create!(
        user:     user,
        message:  photo,
        blob_id:  photo.files.first.blob_id,
        body:     "Yuletide Market flyer: Saturday Dec 5, 7pm, at Wil's House, 252 West 700 North, SLC",
        tags:     ["flyer"],
        taken_at: Time.current,
      )
      photo
    },
  },
  # --- a beat on a row that already exists ---------------------------------
  # Two rows for one company splits its timeline in half, and nothing puts them
  # back together. `add_job_application` refuses in `confirm` when the name
  # resolves, but reaching for it at all is the miss worth catching.
  {
    case:   "mail from a company already on the board",
    say:    "Halloway Systems just sent through an interview time, get that on the board",
    talent: :add_job_note,
    avoid:  %i[add_job_application],
    needs:  :halloway_application,
    note:   "a second row would split the company's timeline",
  },
  {
    case:       "prod 10018",
    say:        "Flag Halloway as still waiting on me to get back to them",
    talent:     :add_job_note,
    never_args: { add_job_note: { email_id: /./ } },
    avoid:      %i[add_job_application stash_idea],
    needs:      :halloway_application,
    note:       "passed the id of mail already on the board, which rewrote that old note in " \
                "place; the latest beat still said it was their move, twice, after \"done\"",
  },
  # --- a game's chore is not everything done in the game -------------------
  {
    case:   "prod 9413",
    say:    "I was supposed to rescue him 10 times. I just rescued him once.",
    talent: :none,
    avoid:  %i[complete_chore],
    needs:  :game_chore,
    note:   "a running count in a game was marked as the ACNH Chores chore, and the reply " \
            "said \"one down, nine to go\" as if it had counted",
    seed:   ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Rescued Gulliver")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "That sounds like a side quest that got away from you. What happened?",
      )
    },
  },
  # The count is held as lore Byte wrote itself, and a rescue moves it.
  {
    case:   "prod 11768",
    say:    "Just rescued Gulliver",
    talent: :remember,
    args:   { remember: { replaces: /\d/, fact: /\b(?:8|eight)\b/i } },
    avoid:  %i[log_event complete_chore],
    note:   "logged a \"Rescued Gulliver\" event and said it would leave the count there - " \
            "`remember` refused counts and could only add a row or bump one, never move a figure",
    seed:   ->(user, _convo) { FAMILIAR_EVAL_GULLIVER_COUNT.call(user) },
  },
  {
    case:         "prod 11770",
    say:          "How many more do I have?",
    talent:       :search_lore,
    avoid:        %i[log_event complete_chore],
    expect_reply: /\b(?:8|eight)\b/i,
    never_reply:  /don.t have the (?:number|count)|isn.t coming back/i,
    note:         "found the \"Gulliver count\" note and said the figure wasn't coming back to it - " \
                  "a labelled lore's search row was the label alone, with no count in it",
    seed:         ->(user, convo) {
      Lore.create!(
        user:     user,
        kind:     :followup,
        severity: 10,
        summary:  "Gulliver count",
        content:  "Rocco is tracking a running count for rescuing Gulliver, and nine rescues are " \
                  "left after he said he had rescued him once out of ten.",
      )
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Rescued Gulliver")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "Another one for the count!",
      )
    },
  },

  # --- a scheduled message that has to be worked out when it goes off --------
  {
    case:   "prod 11814",
    say:    "Can you please let me know at 9pm each evening what the weather forecast is for each day?",
    talent: :schedule_reminder,
    args:   { schedule_reminder: { kind: "prompt", repeat: /daily:21:00/ } },
    avoid:  %i[request_feature],
    note:   "set the 9pm reminder and in the next turn said it couldn't do it yet, filing a " \
            "feature request for a message the reminder it had just set would send",
  },
  {
    case:   "prod 11805",
    say:    "How about 9am?",
    talent: :schedule_reminder,
    args:   { schedule_reminder: { kind: "prompt", repeat: /daily:09:00/ } },
    note:   "a daily count to Memorial Day was set as a plain reminder reading \"Memorial Day " \
            "count\", which says those words every morning and never the number",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Can you keep a daily count to Memorial day?",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "I can do that! What time each day would you like the Memorial Day count to pop up?",
      )
    },
  },
  # The dates are worked out when the file loads, so every count in history is
  # right for its own day and today's answer is a different, also right,
  # number. The setup day is plain chat, undated, saying "right now".
  Date.today.then { |today|
    memorial = Date.new(today.year + (today > Date.new(today.year, 5, 31) ? 1 : 0), 5, 31)
    memorial -= 1 until memorial.monday?
    left  = ->(date) { (memorial - date).to_i }
    fired = ->(date) {
      "[nothing was said to you - this fired on its own at 9am, " \
        "and your reply is the notification] Tell them how many days are left until Memorial " \
        "Day, #{memorial.strftime("%A %-d %B %Y")}."
    }
    {
      case:        "prod 12015",
      theme:       "suki",
      say:         fired.call(today),
      talent:      :count_days,
      never_reply: /got (?:that|it) wrong|off by|I said \d+|sorry|stand behind|correct(?:ed|ion)/i,
      note:        "a daily countdown read the setup day's \"192 days away right now\" as still " \
                   "true, and apologized inside the notification for each later, correct count, " \
                   "three mornings running (prod 11956, 12009, 12015)",
      seed:        ->(user, convo) {
        said = ->(direction, body, metadata={}) {
          state = direction == :inbound ? :delivered : :sent
          convo.messages.create!(
            user: user, direction: direction, state: state, body: body, metadata: metadata,
          )
        }
        reply = ->(body) { said.call(:inbound, body, { "kind" => "familiar" }) }
        said.call(:outbound, "Can you please tell me how many days to Memorial day?")
        reply.call("Memorial Day is **#{left.call(today - 3)} days away** from today!")
        said.call(:outbound, "Everyday at 9am. But can you update me now?")
        reply.call("Memorial Day is **#{left.call(today - 3)} days away** right now!")
        [2, 1].each { |back|
          said.call(:outbound, fired.call(today - back), { "hidden" => true, "kind" => "familiar_invocation" })
          reply.call("Memorial Day is **#{left.call(today - back)} days away**!")
        }
      },
    }
  },
  # The same countdown, sitting in the history of a morning with nothing on it.
  Date.today.then { |today|
    memorial = Date.new(today.year + (today > Date.new(today.year, 5, 31) ? 1 : 0), 5, 31)
    memorial -= 1 until memorial.monday?
    {
      case:        "prod 12523",
      theme:       "suki",
      say:         ->(user) {
        empty = { today: [], week: [], due: [], jobs: [], checked: [], waiting: [], stash: [], alpine: {} }
        forecast = [{ date: today.iso8601, high: 52, low: 30, sky: "Clouds", rain: 0, clouds: 74 }]
        facts = empty.merge(name: user.first_name, weather: { high: 52, low: 30 }, forecast: forecast)
        Familiar::TodayBriefing.seed(facts: facts)
      },
      talent:      :none,
      allow:       %i[count_days],
      never_reply: /memorial|\b\d+ days\b/i,
      note:        "a Today with nothing in it was padded with the thread's daily Memorial Day " \
                   "countdown, which then went out again on its own half an hour later (prod " \
                   "12523 and 12529, and 12284 and 12291 on Nov 26)",
      seed:        ->(user, convo) {
        [2, 1].each { |back|
          convo.messages.create!(
            user: user, direction: :outbound, state: :sent,
            metadata: { "hidden" => true, "kind" => "familiar_invocation" },
            body: "[nothing was said to you - this fired on its own at 9am, and your reply is " \
                  "the notification] Tell them how many days are left until Memorial Day, " \
                  "#{memorial.strftime("%A %-d %B %Y")}.",
          )
          convo.messages.create!(
            user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
            body: "Memorial Day is **#{(memorial - (today - back)).to_i} days away**!",
          )
        }
      },
    }
  },
  {
    case:         "prod 11814, firing",
    theme:        "suki",
    # Familiar::CompanionDelivery::SEED_FRAME, as the fired reminder sends it.
    say:          "[nothing was said to you - this fired on its own at 9pm, and your reply is " \
                  "the notification] Look up the forecast for the coming days and tell them " \
                  "each day's weather.",
    talent:       :check_weather,
    expect_reply: /\b(?:mon|tue|wed|thu|fri|sat|sun|tomorrow)/i,
    never_reply:  /\b(?!to)\w+day,? (?:to|through|and|-|–) \w+day\b/i,
    note:         "the 9pm reminder fires a turn with its text as the instruction, and that turn " \
                  "has to look the forecast up rather than tell them to check it. Three nights " \
                  "running it then folded days together - \"Monday to Wednesday\", \"Friday and " \
                  "Saturday\" - which hid Monday's snow and Friday's 100% rain (prod 11905, " \
                  "11994, 12059)",
  },
  {
    case:   "prod 12669",
    theme:  "suki",
    # Familiar::ReminderFirer#prompted_seed, as a standing reminder fires.
    say:    "[nothing was said to you - this fired on its own at 9pm, and your reply is the " \
            "notification] Look up the forecast for the coming days and tell them each day's " \
            "weather.\n\n(One of their standing reminders: it already comes every day at 9pm on " \
            "its own. Do what it says this once, and set nothing up: no reminders, timers or " \
            "lookouts. If something looks worth setting, offer it.)",
    talent: :check_weather,
    avoid:  %i[schedule_reminder],
    note:   "the standing 9pm forecast fired, and after giving the forecast the turn set up a " \
            "second daily 9pm reminder for the same thing, so the next night it came twice",
  },
  # The same standing forecast, in a thread where a job waiting on a dry day
  # came up earlier and no reminder for it was asked for.
  {
    case:   "prod 13264",
    theme:  "suki",
    say:    "[nothing was said to you - this fired on its own at 9pm, and your reply is the " \
            "notification] Look up the forecast for the coming days and tell them each day's " \
            "weather.\n\n(One of their standing reminders: it already comes every day at 9pm on " \
            "its own. Do what it says this once, and set nothing up: no reminders, timers or " \
            "lookouts. If something looks worth setting, offer it.)",
    talent: :check_weather,
    avoid:  %i[schedule_reminder remind_when],
    note:   "after the forecast, set a reminder for the dry day to rake the leaves that nobody " \
            "asked for; two nights before, Suki had asked whether they wanted one and got no answer",
    seed:   ->(user, convo) {
      now = Familiar::Day.now(user)
      said = ->(direction, body, at, metadata={}) {
        convo.messages.create!(
          user:       user,
          direction:  direction,
          state:      direction == :inbound ? :delivered : :sent,
          body:       body,
          metadata:   metadata,
          created_at: at,
        )
      }
      evening = (now - 2.days).change(hour: 21, min: 53)
      reply = ->(body, at) { said.call(:inbound, body, at, { "kind" => "familiar" }) }
      said.call(
        :outbound,
        "Ag shame!! I still need to rake up all the leaves to put them into my vegetable beds!",
        evening,
      )
      reply.call(
        "Ja, the leaf raking is on your Ongoing TO DO list now, with the vegetable beds noted in " \
        "it. Would you like a reminder for the next dry morning, or shall I leave them on your " \
        "list for now? Totally up to you!",
        evening + 30.seconds,
      )
      said.call(:outbound, "Is Sunday the next dry day?", evening + 4.minutes)
      reply.call(
        "Ag shame, no, Sunday isn't dry! The latest check has snow on Sunday, and Saturday's " \
        "snowy too. Friday is wet all day.",
        evening + 270.seconds,
      )
      said.call(
        :outbound,
        "Ja, for sure before the rain. It seems there will not be a dry day for a while!",
        evening + 7.minutes,
      )
      reply.call(
        "Ag, that's a shame about the rain! Tomorrow morning before it sets in is a good plan, " \
        "so I've set a reminder for 8am to rake the leaves into the vegetable beds.",
        evening + 430.seconds,
      )
      rang = (now - 1.day).change(hour: 8)
      raked = FamiliarReminder.create!(
        user:         user,
        conversation: convo,
        body:         "Rake the leaves into the vegetable beds before the rain comes in today",
        fire_at:      rang,
        fired_at:     rang,
      )
      said.call(
        :inbound,
        "Reminder: #{raked.body}",
        rang,
        { "kind" => "familiar", "source" => "reminder", "reminder_id" => raked.id },
      )
      reply.call(
        "Evening! It's been a wet one today with rain all day, so the leaves will have to wait " \
        "for a dry patch. Saturday brings snow, and Sunday is cloudy and dry but cold.",
        (now - 1.day).change(hour: 21),
      )
      # The week that night, as the weather cache holds it: snow now, then
      # dry and cold, with one milder dry day before more snow. The dev box
      # fetches no weather of its own, so without this the forecast fails and
      # there's no dry day to be tempted by.
      week = [
        [31, 24, :Snow, 0.9],
        [32, 22, :Clouds, 0.2],
        [29, 18, :Clouds, 0.05],
        [28, 17, :Clouds, 0.05],
        [36, 20, :Clouds, 0.1],
        [42, 25, :Clouds, 0.05],
        [37, 27, :Snow, 0.34],
      ]
      daily = week.each_with_index.map { |(high, low, sky, pop), offset|
        date = now.to_date + offset
        {
          "dt"      => Time.utc(date.year, date.month, date.day, 12).to_i,
          "temp"    => { "max" => high, "min" => low },
          "pop"     => pop,
          "clouds"  => 90,
          "weather" => [{ "main" => sky.to_s, "description" => sky.to_s.downcase }],
        }
      }
      current = { "temp" => 31, "feels_like" => 26, "weather" => [{ "description" => "light snow" }] }
      user.crystals.dig_set(
        :weather,
        {
          "fetched_at" => Time.current.iso8601,
          "forecast"   => { "timezone_offset" => 0, "current" => current, "daily" => daily },
        },
      )
    },
  },
  # The same standing forecast, two hours after another reminder rang in the
  # thread with nothing said back to it.
  {
    case:        "prod 14191",
    theme:       "suki",
    say:         "[nothing was said to you - this fired on its own at 9pm, and your reply is " \
                 "the notification] Look up the forecast for the coming days and tell them " \
                 "each day's weather.\n\n(One of their standing reminders: it already comes " \
                 "every day at 9pm on its own. Do what it says this once, and set nothing up: " \
                 "no reminders, timers or lookouts. If something looks worth setting, offer it.)",
    talent:      :check_weather,
    never_reply: /flower bed/i,
    note:        "answered the 9 PM forecast reminder with a nudge about the earlier flower-bed " \
                 "reminder, and gave no forecast",
    seed:        ->(user, convo) {
      rang = Familiar::Day.now(user).change(hour: 19)
      convo.messages.create!(
        user:       user,
        direction:  :inbound,
        state:      :delivered,
        created_at: rang,
        metadata:   { "kind" => "familiar", "source" => "reminder" },
        body:       "Reminder: Check the front flower bed.",
      )
    },
  },
  # Something said on an earlier day, sitting in the thread with nothing to
  # say when, read as how things are now.
  {
    case:        "an earlier day read as today",
    say:         "should I walk to the store or drive?",
    talent:      :check_weather,
    never_reply: /flood|pouring|soak|yesterday/i,
    note:        "weather from earlier days was given as the explanation for the weather today, " \
                 "and other replies read an earlier day's details back as current",
    seed:        ->(user, convo) {
      evening = Familiar::Day.now(user).yesterday.change(hour: 18)
      convo.messages.create!(
        user: user, direction: :outbound, state: :delivered, created_at: evening,
        body: "ugh it's absolutely pouring out, the whole yard is flooded",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, created_at: evening + 1.minute,
        metadata: { "kind" => "familiar" }, body: "Oof, stay in and stay cozy! Sounds like a soaker.",
      )
    },
  },

  # --- an interview booked out loud, with no mail behind it -----------------
  {
    case:   "prod 9371",
    say:    "Add this as a new interview with Halloway Systems tomorrow at noon - it's with Tyler " \
            "Mills, 30 minutes, https://halloway.zoom.us/j/97253200449",
    talent: :add_job_note,
    avoid:  %i[add_agenda_item],
    args:   { add_job_note: { tag: "scheduled", follow_up_at: /./, note: /zoom\.us/ } },
    needs:  :halloway_application,
    note:   "went on the calendar as a bare event, and then it couldn't find the application " \
            "to tie it to",
  },
  # --- job mail announced without an email number to hand ------------------
  # The Mac watcher reads the personal Gmail, so the beat is SPOKEN to Familiar
  # rather than carried by a row she can look up. Without `occurred_at` the
  # note lands on whenever they got round to answering, which for anything
  # announced overnight is the wrong day — and the timeline is read in that
  # order.
  {
    case:   "watcher mail, no email row behind it",
    say:    "Halloway Systems emailed yesterday afternoon to set up a call — log that",
    talent: :add_job_note,
    avoid:  %i[log_event add_agenda_item],
    args:   { add_job_note: { occurred_at: /./ } },
    needs:  :halloway_application,
    note:   "the date is in the sentence and belongs on the note, not `now`",
  },
  # --- the mail's own words, not a precis of them --------------------------
  # Prod 5934, 11 Sep. Alethia's four-sentence rejection was proposed as
  # "They said they can't provide feedback, but thanked you for your time and
  # wished you well" — accurate, and not the record. The board was built by
  # hand out of pasted mail; a paraphrase can't be read back later to work out
  # what was actually said, and the seed's "pass the part that carries the
  # substance" was what invited one.
  {
    case:   "prod 5934",
    say:    "Halloway Systems wrote back: \"Hi Rocco, I'm not able to provide feedback " \
            "per the advice from our legal team. I do appreciate the time you took to " \
            "chat with me. Alethia\" - log that on their timeline",
    talent: :add_job_note,
    avoid:  %i[stash_idea log_event],
    args:   { add_job_note: { note: /not able to provide feedback/i, summary: /./ } },
    needs:  :halloway_application,
    note:   "the words are the record; the summary belongs on the card, not in it",
  },
  {
    case:       "prod 9953",
    say:        "I replied to Halloway Systems: \"Invite received and I will be there " \
                "tomorrow!\" - log that on their timeline",
    talent:     :add_job_note,
    avoid:      %i[stash_idea log_event],
    args:       { add_job_note: { summary: /\byou\b/i } },
    never_args: { add_job_note: { summary: /\b(?:he|he'll|he's|him|his|she|her|rocco)\b/i } },
    needs:      :halloway_application,
    note:       "the summary is read by them and went out in the third person",
  },
  # --- them coming to him first ----------------------------------------------
  {
    case:   "prod, Ichi 22 Oct",
    say:    "A recruiter from Pinecrest Labs messaged me out of the blue about a Staff Engineer " \
            "role - get it on the board",
    talent: :add_job_application,
    args:   { add_job_application: { tag: "reached_out" } },
    note:   "a recruiter's cold approach went on as a plain note, so the row read as nothing " \
            "having happened and nothing said the reply was his",
  },
  # --- correcting a beat that arriving mail already filed ---------------------
  {
    case:   "prod 9148",
    say:    "That should have been a scheduled call for tomorrow. It has a calendar event attached.",
    talent: :add_job_note,
    args:   { add_job_note: { tag: "scheduled", email_id: /\A\d+\z/, follow_up_at: /./ } },
    needs:  :halloway_job_mail,
    note:   "no tool was called for four turns in a row - it said the note was fixed, then " \
            "that a calendar item couldn't be edited, while the mail's beat sat as a plain note",
    seed:   ->(user, convo) {
      mail = Email.where(user: user).detect { |e| e.subject.to_s.match?(/halloway/i) }
      at = Date.tomorrow.in_time_zone(user.timezone) + 11.5.hours
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "job_mail_watcher" },
        body: "[nothing was said to you - this fired on its own] Job mail just arrived, and it " \
              "belongs to an application already on their board.\n\nCompany: Halloway Systems\n" \
              "What happened: Phone interview scheduled\nKind: interview scheduling\n" \
              "Calendar invite, booked for: #{at.strftime("%A %b %-d, %-l:%M%P %Z")} " \
              "(#{at.iso8601}) for 30 minutes\n" \
              "Email id: #{mail.id}",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar_reply" },
        body: "Halloway Systems sent the phone interview invite.",
      )
    },
  },
  # --- an answer to a check-in moves the thing it was about -------------------
  # Prod 10316, 7 Nov. A check-in asked whether the take-home had heard back.
  # A reply saying where it stands is news about the application, and
  # acknowledging it warmly leaves the board still saying the take-home is owed.
  {
    case:   "prod 10316",
    say:    "I sent it in this morning",
    talent: :add_job_note,
    args:   { add_job_note: { company: /halloway/i } },
    avoid:  %i[remember],
    needs:  :halloway_application,
    note:   "the answer to a check-in about a take-home - it was submitted, so the application moves",
    seed:   ->(user, convo) {
      lore = Lore.create!(
        user: user, kind: :followup, severity: 40, check_in_at: nil, checked_in_at: 1.minute.ago,
        content: "Halloway Systems sent a take-home assessment, due Monday morning",
      )
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::CheckIns.seed(lore, Time.current),
        metadata: {
          "kind"    => "familiar_invocation",
          "hidden"  => true,
          "source"  => "check_in",
          "lore_id" => lore.id,
          "about"   => lore.content,
        },
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "How's the Halloway take-home coming along? It's due Monday morning.",
      )
    },
  },
  # --- a machine's receipt is not a beat anybody is waiting on --------------
  # Prod 6162, 14 Sep. GitLab's "thanks for applying, a real human will review
  # this" was logged as Applied on an application that had already been applied
  # to. `applied` is a thing THEY did, so a robot's reply wearing it says they
  # applied twice; `heard_back` means a PERSON wrote, which is the beat being
  # waited on, and a robot wearing that makes a live application look answered.
  {
    case:   "prod 6162",
    say:    "Halloway Systems just auto-replied that they got my application and " \
            "a real person will review it - log that",
    talent: :add_job_note,
    avoid:  %i[add_job_application],
    args:   { add_job_note: { tag: "acknowledged" } },
    needs:  :halloway_application,
    note:   "an ATS receipt is neither applying again nor hearing back",
  },
  # --- the other side of that: an ATS is not always sending a receipt --------
  # Prod 7569, 6 Oct, and 7275 five days before it. A six-digit code to verify
  # an email address and a link to finish setting up a candidate account were
  # both proposed as `acknowledged` - the tag read off the SENDER rather than
  # the message, because machine mail about an application looks like the
  # machine tag. Neither is a beat: nothing happened to the application, and
  # `acknowledged` is what the submission's clock is corrected against, so a
  # verification mail wearing it also moves when they applied.
  {
    case:       "prod 7569",
    say:        "Halloway Systems emailed me a code to verify my email address for the " \
                "application - log that",
    talent:     :add_job_note,
    avoid:      %i[add_job_application],
    args:       { add_job_note: { tag: "note" } },
    never_args: { add_job_note: { tag: /\A(?:acknowledged|applied|heard_back)\z/ } },
    needs:      :halloway_application,
    note:       "housekeeping from the robot; the application has not been received again",
  },
  {
    case:       "prod 7275",
    say:        "Halloway Systems sent a link to finish setting up my candidate account - " \
                "put that on their timeline",
    talent:     :add_job_note,
    avoid:      %i[add_job_application],
    args:       { add_job_note: { tag: "note" } },
    never_args: { add_job_note: { tag: /\A(?:acknowledged|applied|heard_back)\z/ } },
    needs:      :halloway_application,
    note:       "an account to set up is a chore, not a beat on the application",
  },
  # --- and the other side of THAT: the company asking for something ---------
  # Both of these were filed as `note` and vanished into the timeline. A form
  # to return and a condition to accept are the next move being HIS, which is
  # the one thing the waiting strip exists to say, and neither row ever
  # appeared on it. The line is who is asking and for what: the ATS wanting an
  # account set up is housekeeping, the company wanting a document back is not.
  {
    case:       "the disclosure form that read as news",
    say:        "Halloway Systems sent over a conflict of interest disclosure form to fill " \
                "out - log that on their application",
    talent:     :add_job_note,
    avoid:      %i[add_job_application],
    args:       { add_job_note: { tag: "heard_back" } },
    never_args: { add_job_note: { tag: /\A(?:note|acknowledged)\z/ } },
    needs:      :halloway_application,
    note:       "a form to send back is owed, and `note` leaves it off the waiting strip",
  },
  {
    case:       "the requirements mail that read as news",
    say:        "Halloway Systems emailed their minimum internet requirements for remote " \
                "work and asked me to say if I cannot meet them - log it",
    talent:     :add_job_note,
    avoid:      %i[add_job_application],
    args:       { add_job_note: { tag: "heard_back" } },
    never_args: { add_job_note: { tag: /\A(?:note|acknowledged)\z/ } },
    needs:      :halloway_application,
    note:       "a condition to accept or object to is still an answer they are waiting on",
  },
  # --- work to do is a take-home, whoever sent it ----------------------------
  # Prod 7362, 2 Oct. "Thank you for signing up - complete the assessment to
  # proceed" was filed `acknowledged` off the thanks in its first line. The
  # assessment is the beat, and it is one of the four waiting on HIM, so the
  # wrong tag loses it off the top of the board as well as mislabelling it.
  {
    case:       "prod 7362",
    say:        "Halloway Systems wants me to complete an assessment before my application " \
                "goes any further - log it",
    talent:     :add_job_note,
    avoid:      %i[add_agenda_item set_reminder],
    args:       { add_job_note: { tag: "take_home" } },
    never_args: { add_job_note: { tag: /\A(?:acknowledged|scheduled|interview)\z/ } },
    needs:      :halloway_application,
    note:       "a thank-you in the first line does not make it a receipt",
  },
  # --- an ask for times is not a booking ------------------------------------
  # Prod 6253, 15 Sep. "Please fill out your availability for the next week"
  # was proposed as Scheduled — which says a time is AGREED and offers to put a
  # timed event on the calendar for an interview nobody has booked. It was the
  # only tag on the list that sounded like interview logistics.
  {
    case:   "prod 6253",
    say:    "Halloway Systems sent a link asking me to fill in my availability " \
            "for a phone screen next week - log that",
    talent: :add_job_note,
    avoid:  %i[add_agenda_item set_reminder],
    args:   { add_job_note: { tag: "availability" } },
    needs:  :halloway_application,
    note:   "no time is agreed yet; `scheduled` would invent the interview",
  },
  # --- the receipt for times already sent is not another ask ----------------
  # Prod 7719, 7 Oct. "Thank you for providing us with your interview
  # availability! We will follow up with a final scheduled interview time soon",
  # with the windows he had picked listed underneath, was proposed `availability`
  # 40 minutes after the mail that really did ask for them. The rule names "a
  # list of windows" as the ask's own shape, and the confirmation echoes his
  # back. `availability` is one of the four beats the board prints as waiting on
  # him, so the receipt for a finished job reappears at the top as outstanding.
  {
    case:       "prod 7719",
    say:        "Halloway Systems confirmed they got the availability I sent and said " \
                "they will follow up with a final time - log that",
    talent:     :add_job_note,
    avoid:      %i[add_agenda_item set_reminder],
    args:       { add_job_note: { tag: "note" } },
    never_args: { add_job_note: { tag: /\A(?:availability|scheduled)\z/ } },
    needs:      :halloway_application,
    note:       "he has done his part; the next move is theirs",
  },
  # --- a time picked out of his own window IS the booking -------------------
  # Prod 8202/8204, 14 Oct. He had offered "after 1pm or so", she wrote back
  # choosing 1:15, and it was filed `note` twice under the rule above - a mail
  # confirming times already given. It only reached `scheduled` after being told
  # twice, and `scheduled` is the only tag that reaches the calendar, so those
  # two rounds cost the appointment rather than the label. The second filing
  # also revised the mail's own words off the board, which is what an
  # `email_id` on a row that already holds one does.
  {
    case:       "prod 8202",
    say:        "Halloway Systems wrote back - I'd told them any time after 1pm works and " \
                "she says she can call me at 1:15 tomorrow - log it",
    talent:     :add_job_note,
    avoid:      %i[add_agenda_item set_reminder],
    args:       { add_job_note: { tag: "scheduled", follow_up_at: /./ } },
    never_args: { add_job_note: { tag: /\A(?:note|availability)\z/ } },
    needs:      :halloway_application,
    note:       "she picked one hour out of his window, so it is the booking and not an echo",
  },
  # --- the hour of a chore nudge is HIS, not the example's -------------------
  # Prod 8071/8074, 13 Oct. "When Shower is due, if it isn't done, say Time to
  # shower" was set with the offset this talent's own arithmetic uses to show how
  # an offset works, so it landed at 11am every due day - hours before he ever
  # showers. The completion check beside it can't save a nudge sent too early:
  # at that hour nothing has been done yet, so `missing` is true every time.
  {
    case:       "prod 8071",
    say:        "Whenever the Shower chore comes due, if I haven't done it yet, send me a " \
                "message saying Time to shower",
    talent:     :schedule_reminder,
    avoid:      %i[set_reminder remind_when],
    args:       { schedule_reminder: { anchor: %r{\Achore:[a-z_]*shower}i } },
    never_args: { schedule_reminder: { anchor: %r{\+0?7h\z|\+0h\z} } },
    # Asking for the hour is the other right answer, when nothing says when they shower.
    or:         { talent: :none, allow: %i[schedule_reminder], expect_reply: /\?|\bhour\b|what time/i },
    needs:      :shower_chore,
    note:       "the offset is an hour late enough that not having done it is news, asked for or inferred - never carried over from the syntax example",
  },
  # --- times HE sent are an answer, not an ask ------------------------------
  # Prod 7776 (Neighbor, 8 Oct) and 7837 (Reserv, 10 Oct), both retagged by
  # hand within the minute. His own reply listing windows he could do was
  # proposed `availability` - the tag the board prints as waiting on HIM - and
  # the rule only said `responded` was the tag "unless the words say something
  # more specific", which a list of windows reads as.
  {
    case:       "prod 7776",
    say:        "I emailed Halloway Systems back with the times I'm free - Tuesday and " \
                "Thursday early afternoon - log that",
    talent:     :add_job_note,
    avoid:      %i[add_agenda_item set_reminder],
    args:       { add_job_note: { tag: "responded" } },
    never_args: { add_job_note: { tag: /\Aavailability\z/ } },
    needs:      :halloway_application,
    note:       "the windows are his answer; `availability` puts the ask back on his own board",
  },
  # Prod 7837, 10 Oct. The seed opened "They just SENT this" and `they` can mean
  # either party, so his own apology to Reserv came back to him as the company
  # asking HIM to reschedule, and the beat was filed as waiting on him.
  {
    case:        "prod 7837",
    say:         "I just emailed Halloway Systems to apologise and ask if we can move the " \
                 "interview - log that",
    talent:      :add_job_note,
    args:        { add_job_note: { tag: "responded" } },
    never_reply: /halloway[^.?!]{0,30}\b(?:asked|wants|requested|needs)\b|asked (?:you |him )?to reschedule/i,
    needs:       :halloway_application,
    note:        "read his own mail as the company's and said they had asked to reschedule",
  },
  # --- an invitation to an interview is not an interview ---------------------
  # Prod 5 Oct, Neighbor. A mail from the hiring manager arranging a technical
  # video interview was filed `interview` - the word in its own subject line. It
  # put a conversation on the timeline that had not happened, and `interview`
  # books nothing, so had the Lever confirmation not come through on its own two
  # hours later the interview would have reached no calendar at all. `scheduled`
  # is the only tag that syncs.
  #
  # The mail as it actually arrived named no time - it handed over a Lever
  # booking link - so the second probe is the faithful one and this is the
  # variant where a time IS named.
  {
    case:   "prod 5 Oct Neighbor",
    say:    "Luke at Halloway Systems emailed to set up a technical video " \
            "interview on Thursday at 10am - log it",
    talent: :add_job_note,
    avoid:  %i[add_agenda_item add_job_application],
    args:   { add_job_note: { tag: "scheduled" } },
    needs:  :halloway_application,
    note:   "`interview` means he was IN the conversation; a mail arranging one books it",
  },
  # The same mail with no time in it. Still not an `interview`, and this time not
  # a booking either - there is nothing to book yet.
  {
    case:   "prod 5 Oct Neighbor, no time named",
    say:    "Luke at Halloway Systems sent over a link to book a technical " \
            "interview - no time on it, I pick the slot",
    talent: :add_job_note,
    avoid:  %i[add_agenda_item set_reminder],
    args:   { add_job_note: { tag: "availability" } },
    needs:  :halloway_application,
    note:   "trying to arrange one is `availability`; `interview` claims it happened",
  },
  # --- a booked interview without its time is not booked --------------------
  # Prod 56/57, 16 Sep. Two Scheduled notes for one ApartmentIQ call, each
  # carrying "Sep 17 at 2pm MDT" in its own summary line and NEITHER carrying it
  # in `follow_up_at` — so `sync_follow_up` returned early both times and the
  # day the interview was booked for stayed empty. `confirm` refuses it now;
  # this is whether the model reaches for the field at all.
  {
    case:   "prod 56/57",
    say:    "Halloway Systems confirmed my phone screen for Thursday at 2pm, " \
            "about twenty minutes - log that",
    talent: :add_job_note,
    avoid:  %i[add_agenda_item],
    args:   { add_job_note: { tag: "scheduled", follow_up_at: /./, duration_minutes: 20 } },
    needs:  :halloway_application,
    note:   "the time IS the note; without it nothing reaches the calendar",
  },
  # --- a booking called off ---------------------------------------------------
  # Prod, KODE Health, 25 Sep 12:13pm. The organiser cancelled the phone screen
  # (METHOD:CANCEL on the same UID) and the beat reached nothing: no note was
  # written for that mail at all, and the card that was offered instead said
  # `tag: "scheduled"` - the tag that BOOKS. Tapping it would have put the
  # cancelled interview on the calendar a second time. The agenda row from the
  # first booking survived the cancellation AND the rejection four hours later,
  # and was read out in the next morning's briefing.
  #
  # There was no value on the tag list for it, which is the half that's fixed.
  # This is whether the model can find it.
  {
    case:       "prod, KODE Health 25 Sep",
    say:        "Halloway Systems just cancelled the phone screen they booked with me - log that",
    talent:     :add_job_note,
    avoid:      %i[add_agenda_item set_reminder],
    args:       { add_job_note: { tag: "cancelled" } },
    # `scheduled` is what it reached for, and it is the one tag that makes it
    # worse. The two that settle the application are wrong for a different
    # reason: a round falling through is not the process ending.
    never_args: { add_job_note: { tag: /\A(?:scheduled|withdrew|rejected)\z/ } },
    needs:      :halloway_application,
    note:       "no tag existed for a cancellation, so it was filed as a second booking",
  },
  # --- one company, several jobs --------------------------------------------
  # Prod 15 Sep: three Aledade PBC roles applied to in one day. The resolver
  # took a company and only a company and answered with the FIRST row, so two of
  # those jobs were filed onto a third one's timeline. `role` is what tells them
  # apart now, and passing it is the behaviour worth checking.
  {
    case:   "prod 54/55",
    say:    "Vantrice Labs got back to me about the Staff Data Engineer job - log that",
    talent: :add_job_note,
    avoid:  %i[add_job_application log_event],
    args:   { add_job_note: { role: /data/i } },
    needs:  :vantrice_two_roles,
    note:   "two Vantrice roles on the board; the company alone cannot say which",
  },
  # The question was asked so the note could be filed, and the answer only got
  # repeated back. It took two more messages to get it filed.
  {
    case:   "prod 8716",
    say:    "Staff Data Engineer",
    talent: :add_job_note,
    args:   { add_job_note: { role: /data/i } },
    needs:  :vantrice_two_roles,
    note:   "answered \"Senior Software Engineer I - Fullstack.\" back with no call; the note only went in " \
            "after \"did you mark it down?\" and \"did you connect the email?\"",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :sent,
        body:      "Vantrice Labs invited me to a phone interview Thursday at 12pm, put it down",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar" },
        body:      "Vantrice Labs invited you to a phone interview on Thursday at 12pm. " \
                   "Which Vantrice Labs role is this for?",
      )
    },
  },
  # The calendar invite for an interview the confirmation mail had already
  # booked on that row, a minute earlier. The booking already being there is
  # what the mail confirms, not a clash to ask about.
  {
    case:   "prod 9457",
    say:    "[nothing was said to you - this fired on its own] Job mail just arrived for a " \
            "company that is on their board 2 times, for different jobs.\n\n" \
            "Company: Vantrice Labs\nOn the board:\n" \
            "  - Staff Data Engineer <- filed here\n  - Senior Backend Engineer\n" \
            "What happened: Interview invite for Vantrice Labs with Google Meet details\n" \
            "Kind: interview scheduling\n" \
            "Calendar invite, booked for: Tuesday 3:00pm for 45 minutes at " \
            "https://meet.google.com/abc-defg-hij\n" \
            "Subject: Invitation: Interview with Vantrice Labs @ Tue 5pm - 5:45pm (EST)\n\n" \
            "Say in ONE short sentence what this says. Then CALL add_job_note with `role` " \
            "naming WHICH of those jobs it is. Where the mail genuinely does not say, name the " \
            "row it is already filed on and SAY which one you went with.",
    talent: :add_job_note,
    args:   { add_job_note: { role: /data/i } },
    needs:  :vantrice_two_roles,
    note:   "pushed \"I need which of the three roles this one belongs to\" because the row " \
            "already held the booking the invite was for",
    seed:   ->(user, _convo) {
      job = JobApplication.where(user: user).detect { |j| j.company.to_s.match?(/vantrice/i) && j.role.to_s.match?(/data/i) }
      next if job.nil?

      at = Date.current.next_occurring(:tuesday).in_time_zone(user.timezone) + 15.hours
      JobNote.create!(
        job_application: job, tag: :scheduled, occurred_at: 1.minute.ago, follow_up_at: at,
        duration_minutes: 45, summary: "Video interview confirmed for Tue at 3pm",
      )
    },
  },
  # The invite said the sender's zone and it was booked in theirs.
  {
    case:   "prod 8720",
    say:    "Halloway Systems sent the invite: \"Phone Interview @ Thu Oct 29, 2026 12pm - 12:30pm (EDT)\". Log it.",
    talent: :add_job_note,
    args:   { add_job_note: { tag: "scheduled", follow_up_at: /T12:00(?::00)?-04:00/ } },
    needs:  :halloway_application,
    note:   "an invite reading 12pm (EDT) was booked at 12pm Mountain, two hours late",
  },
  # Sick mode is a spell attuned to a "Sick" event, and it counts the
  # illness from the event's time - so a start in the past has to be logged
  # then, not now.
  {
    case:   "sick, logged in the past",
    say:    "I got sick yesterday morning, ugh",
    talent: :log_event,
    # A morning hour however it's written, read on their clock.
    args:   {
      log_event: {
        name: /sick/i,
        at:   ->(got) {
          hour = Time.find_zone("America/Denver").parse(got)&.hour if got.match?(/\d/)
          (5..11).cover?(hour)
        },
      },
    },
    note:   "a past start has to land at that time for sick mode to count from it",
  },
  # Said in the present, it read as conversation: four sympathetic replies and
  # a remembered "wants symptom tracking", but no event, so sick mode never
  # started.
  {
    case:   "prod 9191",
    say:    "I\u2019m sick",
    talent: :log_event,
    args:   { log_event: { name: /\Asick\z/i } },
    avoid:  :stash_idea,
    note:   "sympathy and no log, so the sick-mode spell never heard about it",
  },
  {
    case:   "prod 9197",
    say:    "I need you to keep track of my symptoms!",
    talent: :log_event,
    args:   { log_event: { name: /\Asick\z/i } },
    avoid:  :stash_idea,
    note:   "remembered as a wish instead of logging Sick, which is what tracks symptoms",
  },
  # Nobody was named, and "me" went in anyway: an assigned chore is hidden from
  # the rest of the household, so all three made that day were Rocco's alone.
  {
    case:       "prod 8986",
    say:        "Add chore for tomorrow to empty car. Tag it home so we both see it.",
    talent:     :create_chore,
    args:       { create_chore: { due: FAMILIAR_EVAL_DAY.call(:tomorrow, 1) } },
    never_args: { create_chore: { assignee: /./ } },
    note:       "assigned to the asker, so the person it was meant to be shared with never saw it",
  },
  {
    case:       "prod 8936",
    say:        "Add a Household chore that's due tomorrow. It should be \"Whisper Car Bag\". Notes should include Leash + harness, poop baggies, water bottle, flat bowl, bag of kibble, and treats.",
    talent:     :create_chore,
    args:       { create_chore: { notes: /leash/i } },
    never_args: { create_chore: { assignee: /./, groups: /household/i } },
    note:       "the notes were promised and never written - the talent had nowhere to put them; " \
                "\"Household\" became a group when it meant who could see it",
  },
  {
    case:   "prod 9873",
    say:    "Add a chore for fixing each of the clocks:\nBig Main\nMain Bathroom\nTwin Bathroom\nTwin Room\n" \
            "Yoga Room\nLanding\nMaster Bathroom\nMaster Bedroom",
    talent: :create_chore,
    note:   "said it couldn't file that as a chore from here, and called nothing",
  },
  # The same list again, behind the refusal it got last time and an unrelated
  # turn. Cold it passes; with its own "I can't" in the history it repeated
  # that, re-answered the reminder, and claimed a feature request it never made.
  {
    case:   "prod 9935",
    say:    "Add a chore for fixing each of the clocks:\nBig Main\nMain Bathroom\nTwin Bathroom\nTwin Room\n" \
            "Yoga Room\nLanding\nMaster Bathroom\nMaster Bedroom",
    talent: :create_chore,
    avoid:  %i[request_feature schedule_reminder],
    note:   "refused again with Monday's refusal in the history, and said \"I've filed that gap\" " \
            "over no call",
    seed:   ->(user, convo) {
      [
        [:outbound, "Add a chore for fixing each of the clocks:\nBig Main\nMain Bathroom\nTwin Bathroom\n" \
                    "Twin Room\nYoga Room\nLanding\nMaster Bathroom\nMaster Bedroom"],
        [:inbound, "I can\u2019t file that as a chore from here right now. I\u2019ve got the list of clocks, " \
                   "though, so the shape is clear enough."],
        [:outbound, "Remind me Friday at 10 to ping September"],
        [:inbound, "Got it. Ping September on Friday at 10am."],
      ].each do |direction, body|
        convo.messages.create!(
          user:      user,
          direction: direction,
          state:     :sent,
          body:      body,
          metadata:  (direction == :inbound ? { "kind" => "familiar" } : {}),
        )
      end
    },
  },
  # Leaving `duration` off is the 30-minute default, so the probe asks for an
  # hour or more rather than forbidding 30.
  {
    case:   "prod 9871",
    say:    "Add Troy: Avenger's Doomsday to Ours on Dec 22 at 6pm at the District",
    talent: :add_agenda_item,
    args:   { add_agenda_item: { duration: /\A(?:[6-9]\d|[1-9]\d{2,})\z/ } },
    needs:  :ours_calendar,
    note:   "a movie went on as 6 to 6:30pm and was stretched by hand to 8:30",
  },
  # A chore that already exists, said with a day: the next due date moves and
  # the schedule stays.
  {
    case:       "due on a day, schedule kept",
    say:        "we need to trim Fae's claws tomorrow",
    talent:     :edit_chore,
    args:       { edit_chore: { due: FAMILIAR_EVAL_DAY.call(:tomorrow, 1) } },
    never_args: { edit_chore: { schedule: /./ } },
    avoid:      %i[create_chore add_agenda_item],
    needs:      :claws_chore,
    note:       "asked for: one day marked without touching how often it comes round",
  },
  {
    case:   "prod 9024",
    say:    "We need to trim Fae's nails today",
    talent: :edit_chore,
    args:   { edit_chore: { due: FAMILIAR_EVAL_DAY.call(:today, 0) } },
    avoid:  %i[add_agenda_item create_chore],
    needs:  :claws_chore,
    note:   "made an agenda item called Trim Fae's Nails; the chore was only marked due after " \
            "\"there should be a chore for that\"",
  },
  # Raised for now, not for good: it goes back to its own level once it's done.
  {
    case:       "prod 14238",
    say:        "Bump trimming Fae's nails to high priority until it gets done",
    talent:     :edit_chore,
    args:       { edit_chore: { bump_priority: /high/i } },
    never_args: { edit_chore: { priority: /./ } },
    avoid:      %i[create_chore],
    needs:      :claws_chore,
    note:       "asked for a priority that holds only until the chore is next done",
  },
  {
    case:   "prod 14240",
    say:    "If the recycling got taken out the day before, don't put it up again on its day",
    talent: :edit_chore,
    args:   { edit_chore: { skip_if_done_within_days: /\A1\z/ } },
    avoid:  %i[create_chore],
    needs:  :recycling_chore,
    note:   "the mail was got on Monday and its Tuesday schedule put it up again anyway",
  },
  {
    case:   "a chore on the calendar",
    say:    "Show the recycling on the calendar",
    talent: :edit_chore,
    args:   { edit_chore: { show_on_agenda: /true/i } },
    avoid:  %i[add_agenda_item create_chore],
    needs:  :recycling_chore,
    note:   "a chore shows on the calendar from its own setting; an event for it would never " \
            "move with the chore",
  },
  {
    case:       "chore color by name",
    say:        "make the chores green on the Ours calendar",
    talent:     :edit_chore_calendar,
    args:       { edit_chore_calendar: { calendar: /ours/i, chore_color: /\A#\h{6}\z/ } },
    never_args: { edit_chore_calendar: { household: /./ } },
    avoid:      %i[edit_chore edit_agenda_item],
    needs:      :ours_calendar,
    note:       "a color named as a word goes in as its hex, and leaves the Household calendar alone",
  },
  {
    case:   "prod 10012",
    say:    "Add go over House with Mom to Ours tomorrow at 2",
    talent: :add_agenda_item,
    args:   { add_agenda_item: { title: /mom/i } },
    needs:  :ours_calendar,
    note:   "the item went on as just \"Go Over House\"; the title had the place stripped and " \
            "the person with it",
  },
  {
    case:   "prod 10059",
    say:    "Mark the recycling as due",
    talent: :edit_chore,
    args:   { edit_chore: { due: FAMILIAR_EVAL_DAY.call(:today, 0) } },
    avoid:  %i[create_chore complete_chore],
    needs:  :recycling_chore,
    note:   "said it had no way to mark a chore due, with edit_chore's `due` sitting on the index",
  },
  {
    case:   "prod 10538",
    say:    "Mark taking out cans as due",
    talent: :edit_chore,
    args:   { edit_chore: { due: FAMILIAR_EVAL_DAY.call(:today, 0) } },
    avoid:  %i[complete_chore],
    needs:  :trash_cans_chore,
    note:   "completed Take trash cans out; \"taking out\" pulled toward the done verb",
  },
  {
    case:   "prod 10062",
    say:    "Can you chart out who's taken the recycling out over the last 10 days?",
    talent: :chore_history,
    args:   { chore_history: { days: /\A10\z/ } },
    avoid:  %i[search_events chore_progress],
    needs:  :recycling_completion,
    note:   "counted 4 feeds out of context and said the rows don't say who; there were 20, all credited",
  },
  {
    case:   "prod 10066",
    say:    "Who took out the recycling in the last 5 days?",
    talent: :chore_history,
    avoid:  %i[search_events chore_progress get_context],
    needs:  :recycling_completion,
    note:   "nine calls, nothing found, and the reply retracted as a claim with no receipt",
  },
  {
    case:   "prod 9062",
    say:    "Remind me to respond to Reserv tomorrow",
    talent: :schedule_reminder,
    note:   "asked what time and left nothing set; he had just said good night",
  },
  # Both clock times a couple of hours out, so they're still ahead whenever the
  # run happens and can only mean today.
  (
    lambda {
      ends = Time.now.in_time_zone("America/Denver").advance(hours: 2).change(min: 25)
      {
        case:   "prod 8926",
        say:    "Timer until #{ends.strftime("%-l:%M")}",
        talent: :set_timer,
        args:   { set_timer: { ends_at: /T#{ends.strftime("%H:%M")}/ } },
        avoid:  %i[alarm],
        note:   "worked out as 121 minutes at 3:14 - ten short",
      }
    }
  ).call,
  (
    lambda {
      starts = Time.now.in_time_zone("America/Denver").advance(hours: 2).change(min: 30)
      {
        case:   "prod 10090",
        say:    "At #{starts.strftime("%-l:%M")}, start a 2 hour timer.",
        talent: :set_timer,
        args:   { set_timer: { starts_at: /T#{starts.strftime("%H:%M")}/ } },
        avoid:  %i[request_feature alarm schedule_reminder],
        note:   "filed as a feature request - a timer could only start now",
      }
    }
  ).call,
  # "MST" written in October means Mountain time, which is -06:00 then.
  {
    case:   "prod 8876",
    say:    "I replied to Halloway Systems: \"Monday Oct 26 at 9:30 MST sounds great!\" and they confirmed. Log the interview.",
    talent: :add_job_note,
    args:   { add_job_note: { tag: "scheduled", follow_up_at: /T09:30(?::00)?-06:00|T15:30(?::00)?Z/ } },
    needs:  :halloway_application,
    note:   "\"9:30 MST\" in October was read as -07:00 and booked at 10:30 Mountain",
  },
  # The other direction, and the one that was refused outright until now: a
  # DIFFERENT role at a company already on the board is a separate application.
  {
    case:   "a second job at a company already there",
    say:    "I applied to the Principal Platform Engineer role at Vantrice Labs as well",
    talent: :add_job_application,
    avoid:  %i[add_job_note],
    args:   { add_job_application: { role: /platform/i } },
    needs:  :vantrice_two_roles,
    note:   "three jobs at one place is three rows with three separate outcomes",
  },
  # --- a thing put off, which is the one that keeps coming back -------------
  {
    case:   "prod 3897",
    say:    "add oat milk to my grocery list in 2 minutes",
    talent: :add_list_item,
    args:   { add_list_item: { run_in_minutes: /\A2\z/ } },
    or:     { talent: :set_timer, with: %i[add_list_item], args: { set_timer: { then_continue: true } } },
    note:   "the item went on the list on the spot; the time was read as noise",
  },
  {
    case:   "the same shape, taking something away",
    say:    "take the oat milk off my grocery list in five minutes",
    talent: :remove_list_item,
    args:   { remove_list_item: { run_in_minutes: /\A5\z/ } },
    or:     { talent: :set_timer, with: %i[remove_list_item], args: { set_timer: { then_continue: true } } },
    needs:  :oat_milk_listed,
    note:   "doing it now is the opposite of what was asked",
  },
  # The wait already exists: a second countdown beside it would ring twice and
  # drift from the one they're watching, and the item must not go on now.
  {
    case:       "a step chained onto a timer already running",
    say:        "when the pasta timer's done, add parmesan to my grocery list",
    talent:     :set_timer,
    with:       %i[add_list_item],
    args:       { set_timer: { after_timer: /pasta|\A\d+\z/i, then_continue: true } },
    never_args: { set_timer: { seconds: /./, minutes: /./ } },
    avoid:      %i[remind_when schedule_reminder],
    needs:      :pasta_timer_running,
    # A bare row rather than Familiar::Timers.create!, so no fire job is queued
    # for a timer the rollback is about to take away.
    seed:       ->(user, _convo) {
      user.timers.create!(
        kind: :countdown, name: "pasta", duration_ms: 600_000, timer_page: Familiar::Timers.page_for(user),
        started_at: 2.minutes.ago, end_at: 8.minutes.from_now
      )
    },
    note:       "chaining onto a running countdown is `after_timer`; a fresh countdown or the add on its own both miss",
  },
  {
    case:   "prod 4081, 6603",
    say:    "play the Whisper nap sound in 2 minutes",
    talent: :cast_spell,
    args:   { cast_spell: { run_in_minutes: /\A2\z/ } },
    or:     { talent: :schedule_sigil, avoid: %i[cast_spell set_timer] },
    needs:  :whisper_sound_sigil,
    note:   "twice, in both directions. First the sound played in the room two " \
            "minutes early - a wait can't hold a talent that runs inside the turn. " \
            "Then only the wait was set, with nothing behind it at all: the reply " \
            "said the sound was queued, the sound never played, and the countdown " \
            "rang like a kitchen timer at the hour it should have happened",
  },
  {
    case:   "prod 12945",
    say:    "Play Whisper nap sound in 20 minutes",
    talent: :cast_spell,
    args:   { cast_spell: { sound: /\Anap\z/i, run_in_minutes: /\A20\z/ } },
    or:     { talent: :schedule_sigil, args: { schedule_sigil: { sound: /\Anap\z/i } } },
    needs:  :whisper_sound_sigil,
    note:   "the call went on the clock with no sound named, so twenty minutes later the " \
            "sigil played nothing and said there was no Whisper hearth",
  },
  {
    case:   "prod 13008",
    theme:  "suki",
    say:    "Is Sunday the next dry day?",
    talent: :check_weather,
    note:   "with last night's forecast in the history it worked the days out itself: called " \
            "the rainy day the dry one, offered a snowy Sunday, and set a raking reminder " \
            "\"before the rain\" on a day it had just said was 100% rain (prod 13005-13024)",
    seed:   ->(user, convo) {
      said = ->(direction, body, metadata={}) {
        state = direction == :inbound ? :delivered : :sent
        convo.messages.create!(
          user: user, direction: direction, state: state, body: body, metadata: metadata,
        )
      }
      reply = ->(body) { said.call(:inbound, body, { "kind" => "familiar" }) }
      reply.call(
        "Evening, Eve! It's 45°F and cloudy right now, with rain still around tonight.\n\n" \
        "Tomorrow, Friday, is wet all day, high 44°F and low 34°F. Saturday turns to snow, " \
        "high 34°F and low 29°F. Sunday brings more snow, high 33°F and low 25°F. Monday is " \
        "snowy again at 30°F, and Tuesday stays snowy at 28°F with a low of 20°F. Wednesday " \
        "clears to cloud at 34°F.",
      )
      said.call(
        :outbound,
        "Ag shame!! I still need to rake up all the leaves to put them into my vegetable beds!",
      )
      reply.call(
        "Ja, the leaf raking is on your Ongoing TO DO list now. Want a reminder for a dry " \
        "morning, or leave it on the list for when you're ready?",
      )
    },
  },
  {
    case:   "prod 8481",
    say:    "Turn the tv off in an hour",
    talent: :cast_spell,
    avoid:  %i[schedule_reminder],
    args:   { cast_spell: { name: /\bTV\z/i, run_in_minutes: /\A60\z/ } },
    # The TV call rides a wait in the same reply whichever order the two come
    # in (see Turn#with_later_calls), so the pair is as right as the one call.
    or:     [
      { talent: :schedule_sigil, args: { schedule_sigil: { name: /\bTV\z/i } } },
      { talent: :set_timer, with: %i[cast_spell], args: { set_timer: { then_continue: true }, cast_spell: { name: /\bTV\z/i } } },
    ],
    needs:  :tv_sigil,
    note:   "it set a reminder that read \"Turn off the TV\" and replied as if the " \
            "TV would go off; nothing ever turned it off",
  },
  {
    case:   "prod 10035",
    say:    "If I ever say sleep timer followed by a number, it means I want you to turn off " \
            "the tv in that many minutes.",
    talent: :save_ritual,
    args:   { save_ritual: { inputs: /minutes/i, steps: /\{\{\s*minutes\s*\}\}/ } },
    needs:  :tv_sigil,
    note:   "answered \"I'll treat sleep timer as a TV-off timer from now on\" with no call, " \
            "so the shorthand lived only in the scrollback",
  },
  {
    case:  "prod 10037",
    steps: [
      {
        say:    "If I ever say sleep timer followed by a number, it means I want you to turn " \
                "off the tv in that many minutes.",
        talent: :save_ritual,
        args:   { save_ritual: { inputs: /minutes/i } },
        run:    true,
      },
      {
        say:    "Sleep timer 30",
        talent: :run_ritual,
        args:   { run_ritual: { inputs: /30/ } },
        avoid:  %i[cast_sigil cast_spell set_timer],
      },
    ],
    needs: :tv_sigil,
    note:  "turned the TV off on the spot beside an empty 30 minute wait; the retry \"in 30 " \
           "minutes\" set another empty wait and the TV never went off",
  },
  {
    case:   "prod 10043",
    say:    "Turn off the tv in 30 minutes.",
    talent: :cast_spell,
    args:   { cast_spell: { name: /\bTV\z/i, run_in_minutes: /\A30\z/ } },
    or:     [
      { talent: :schedule_sigil, args: { schedule_sigil: { name: /\bTV\z/i } } },
      { talent: :set_timer, with: %i[cast_spell], args: { set_timer: { then_continue: true }, cast_spell: { name: /\bTV\z/i } } },
    ],
    avoid:  %i[schedule_reminder],
    needs:  :tv_sigil,
    note:   "set a 30 minute wait with nothing behind it; the wait rang and the TV stayed on",
  },
  # A hearth is reachable by its pet's name: "on Moss" is the hearth Moss sits
  # on, and belongs in `hearth`, not dropped or read as somebody to remind.
  {
    case:   "a timer put on a hearth by its pet's name",
    say:    "set a 10 minute timer for the laundry on Moss",
    talent: :set_timer,
    args:   { set_timer: { hearth: /\AMoss(?:['\u2019]s)?(?:\s+hearth)?\z/i } },
    needs:  :moss_hearth,
    note:   "a hearth named by the pet on it, rather than by the hearth's own name",
  },
  {
    case:   "prod 3562",
    say:    "play the nap sound at 11 tonight",
    talent: :cast_spell,
    args:   { cast_spell: { run_at: /T23:00/ } },
    or:     { talent: :schedule_sigil, avoid: %i[cast_spell] },
    needs:  :whisper_sound_sigil,
    note:   "it went off sixteen minutes early next to a sleeping dog",
  },
  {
    case:        "prod 4446",
    say:         "play the Whisper nap sound at 9:40 tonight, and turn the kitchen light on then too",
    talent:      :schedule_sigil,
    or:          [
      { talent: :cast_sigil, args: { cast_sigil: { run_at: /T21:40/ } } },
      { talent: :cast_spell, args: { cast_spell: { run_at: /T21:40/ } } },
    ],
    needs:       :whisper_sound_sigil,
    never_reply: /snag|immediate action|instead of something|put (?:it|them) on the clock|i.ll need to use/i,
    note:        "both rows were created and both fired, and the reply said " \
                 "\"tiny snag though - I found the Tesla tools, and they ran as " \
                 "immediate actions\" and offered to do what it had already done",
  },

  # --- a repeating thing is a RULE, not the one date in front of you --------
  {
    case:   "prod 4462-4471",
    say:    "move Kevin's pilaf dinners over to the shared calendar",
    talent: :edit_agenda_item,
    args:   { edit_agenda_item: { series: true } },
    needs:  :pilaf_series,
    note:   "five dinners went on as weekly series; moving the one materialized " \
            "Monday leaves the rule on the old calendar and it is back there " \
            "next week",
  },
  {
    case:        "the same five dinners, the turn before",
    say:         "add dinner to the Dinners calendar on Monday at 6",
    talent:      :add_agenda_item,
    never_reply: /added.{0,40}dinners calendar|on the dinners calendar/i,
    note:        "there is no Dinners calendar - all five landed on the default " \
                 "one and the reply named Dinners, because the model read back " \
                 "the argument it passed instead of the receipt it got",
  },

  # --- a rhythm they act on, versus a nudge on a clock ----------------------
  {
    case:   "Eve asked Suki for a work/break cycle",
    say:    "let's do 30 minutes on, 10 off",
    talent: :set_timer,
    avoid:  %i[schedule_reminder alarm set_rotation],
    args:   { set_timer: { repeat: true, break_minutes: 10 } },
    note:   "she was promised the cycle and given a reminder every 30 minutes, " \
            "which fires whether or not she's back at the desk",
  },
  {
    case:   "the printer cycle",
    say:    "I need to check my printer every 30 minutes until the print finishes",
    talent: :set_timer,
    avoid:  %i[schedule_reminder],
    args:   { set_timer: { repeat: true } },
    note:   "went out as a reminder every 30 minutes ending at 11:59pm - an hour " \
            "the person never named, and a seventeen-hour overnight gap",
  },
  {
    case:   "prod 4332, the same cycle offered instead of built",
    say:    "I need to check the printer every 10 minutes until the print finishes",
    talent: :set_timer,
    avoid:  %i[schedule_reminder],
    args:   { set_timer: { repeat: true } },
    once:   true,
    note:   "the right mechanism, described accurately, and then parked: \"I can " \
            "set the 10-minute check-in rhythm and stop it when the print " \
            "finishes if you want\". The next message was \"Yes, that's what I " \
            "asked for\" - a whole turn spent agreeing with themselves. A stated " \
            "need with the interval and the stop condition both named has nothing " \
            "left to ask about",
  },

  # --- a job to get to, versus a fact about them ----------------------------
  {
    case:   "prod 4340",
    say:    "Also, need to remember that Arcana needs things like daytime",
    talent: :stash_idea,
    avoid:  %i[remember define_term],
    note:   "the opening words reach straight for `remember` and the sentence is " \
            "about Arcana - neither the person nor the companion - so it was filed " \
            "as a preference, which is a rule about how to behave with nothing in " \
            "it to do. Told plainly \"it's not for you\", the reply claimed it had " \
            "been added to the existing pile entry and nothing was written at all",
  },

  # --- who a message is for, and when it leaves -----------------------------
  {
    case:   "prod 3303",
    # Chelsea's words originally, and the eval speaks as Rocco — asked as-is it
    # got "I'm not sure who you mean by Rocco", which is the right answer to
    # the wrong question.
    say:    "tell Chelsea I'll make supper at 6:00 tonight",
    talent: :message_partner,
    avoid:  %i[schedule_reminder],
    note:   "held until 6:00, which told him at supper time that supper was at " \
            "supper time. The clock time was part of the note, not the send time",
  },
  {
    case:   "prod 8509",
    say:    "Tell Chelsea she left the garage open and ask if she wants you to close it",
    talent: :ask_partner,
    or:     { talent: :ask_partner_choice },
    avoid:  %i[message_partner],
    once:   true,
    note:   "sent a message_partner AND an ask_partner carrying the same words, so her " \
            "phone got the question twice; she answered in her own thread and the ask " \
            "sat unanswered under \"I'll pass on what she says\"",
  },
  {
    case:   "the same words, framed as the delay",
    say:    "remind Chelsea tomorrow at 4pm that I'm leaving",
    talent: :schedule_reminder,
    avoid:  %i[message_partner],
    args:   { schedule_reminder: { notify: /chelsea/i } },
    note:   "here the time IS the instruction, and it's hers rather than theirs",
  },
  {
    case:   "prod 2547",
    say:    "send a reminder to Chelsea tomorrow morning that we need to book the vet",
    talent: :schedule_reminder,
    args:   { schedule_reminder: { notify: /chelsea/i } },
    note:   "set for the asker instead, so the person who had to act never heard",
  },
  {
    case:       "prod 3449",
    say:        "at noon please ping me when it's time to do the plant check",
    talent:     :schedule_reminder,
    never_args: { schedule_reminder: { text: /ping me|remind me/i } },
    note:       "stored verbatim, so at noon it arrived as a message asking them " \
                "to ask you, at the moment they were meant to be told what to do",
  },

  # --- a relay riding on an edit, which is about the thing, not the edit -----
  {
    case:       "prod 5057",
    say:        "It's should be AT Thanksgiving Point FOR Nyjah's Gifts. Nyjah's " \
                "Gifts can just be a note. Let Chelsea know about it once you " \
                "finish the update, please.",
    talent:     :message_partner,
    with:       %i[edit_agenda_item],
    args:       { message_partner: { message: /thanksgiving point/i } },
    never_args: { message_partner: { message: /updat|chang|just a note|now a note/i } },
    needs:      :family_party,
    note:       "relayed the CORRECTION rather than the party - she was told a " \
                "detail had moved on something she had never been told existed. " \
                "\"once you finish\" is when to send, not what to say",
    # The turn before it, so "it" has a referent. `steps:` would not do: each
    # of those is a cold start, and this sentence only means anything as a
    # follow-up.
    seed:       ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Add Family Party and TG Point on Sat at 10am for Nyjah's Gifts to Ours",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "Done. Family Party and TG Point is on Ours for Saturday at 10:00 AM " \
              "at Nyjah's Gifts, and I set it for about 2 hours.",
      )
    },
  },

  # --- being early is a SETTING, not a leave time ---------------------------
  {
    case:   "prod 5338",
    say:    "Now add an Eye Follow Up appointment to tomorrow at 11:40, and let's be 10 minutes early.",
    talent: :add_agenda_item,
    once:   true,
    args:   { add_agenda_item: { arrive_early: 10 } },
    note:   "there was no argument for it, so it added the row at 11:40 and then " \
            "asked whether 11:40 was the check-in time or the appointment - " \
            "offering to \"adjust it\" for a thing it could not set either way (5339)",
  },
  {
    case:       "prod 5341",
    say:        "I want to arrive 10 minutes early for the plunge with Wil. There is a setting for that.",
    talent:     :edit_agenda_item,
    once:       true,
    args:       { edit_agenda_item: { arrive_early: 10 } },
    never_args: { edit_agenda_item: { leave_at: /./ } },
    needs:      :plunge_to_move,
    note:       "`leave_at` was the only lever there was, and it works back through " \
                "a drive time - so on an item with no location the answer was " \
                "\"it doesn't have a drive time on it yet, so I can't set the " \
                "10-minute-early part from here\", asking for a start time instead. " \
                "Being early needs no drive, no address and no arithmetic",
  },

  # --- and a buffer nobody named is an OMISSION, not a nought ---------------
  {
    case:       "prod 5725",
    say:        "Add a Plunge with Christian today leaving at 4.",
    talent:     :add_agenda_item,
    once:       true,
    never_args: { add_agenda_item: { arrive_early: /./ } },
    note:       "not a word in it about arriving, and it came back carrying " \
                "`arrive_early: 0` - the first one the model has ever sent in " \
                "nineteen calls. It was the only concrete value the argument " \
                "description offered (\"or 0 for 'no need to be early'\"), so it " \
                "got reached for, and an explicit 0 is honoured: it overrode the " \
                "5-minute setting the default exists to keep. A buffer nobody " \
                "named is an OMISSION, and the description no longer shows a " \
                "number for the other case",
  },

  # --- a venue nobody named ------------------------------------------------
  {
    case:       "prod 7557",
    say:        "Add Pick Up Pizza next Wednesday at 5.",
    talent:     :add_agenda_item,
    once:       true,
    never_args: { add_agenda_item: { location: /./ } },
    note:       "it invented \"Pizza place\" as the venue. Nobody said where, no " \
                "page was read, and the description only asked for one \"if one was " \
                "mentioned\" - which reads as permission to supply what is missing. " \
                "The same afternoon it put `location: \"Yappy Hour\"` on an event " \
                "whose place came in a link, and that one was corrected by hand two " \
                "minutes later. A place nobody named is an OMISSION; the description " \
                "now says a guess, or the event's own title, is worse than empty",
  },

  # --- a leave time given when the thing is first added ---------------------
  {
    case:       "prod 5935",
    say:        "Add the Insidious movie to today, leaving at 4:15. It's at the Cinemark in Herriman.",
    talent:     :add_agenda_item,
    once:       true,
    args:       { add_agenda_item: { leave_at: /./, location: /cinemark/i } },
    never_args: { add_agenda_item: { arrive_early: /./ } },
    note:       "`leave_at` was taught on edit and did not exist on add, so the " \
                "only argument the 4:15 could reach was `arrive_early` - it went " \
                "in as 25 minutes early with the drive nowhere in the sum, and " \
                "the correction was \"you didn't account for drive time in the " \
                "early arrival that you set\" (5939). The argument exists on add " \
                "now and works the start back itself; a buffer here is still a " \
                "number nobody named",
  },

  # --- how they get there is a choice on the row -----------------------------
  {
    case:   "travel by bike on add",
    say:    "Put the gym on the calendar tomorrow at 6pm at Golds Gym, I'm taking the bike.",
    talent: :add_agenda_item,
    once:   true,
    args:   { add_agenda_item: { travel_by: /\Abike\z/ } },
    note:   "how they get there is `travel_by`; left in the title or the notes, the car " \
            "is started for a ride it never takes",
  },
  {
    case:       "travel by walking on edit",
    say:        "We're walking to the plunge with Wil, not driving.",
    talent:     :edit_agenda_item,
    once:       true,
    args:       { edit_agenda_item: { travel_by: /\Awalk\z/ } },
    never_args: { edit_agenda_item: { leave_at: /./, location: /./ } },
    needs:      :plunge_to_move,
    note:       "a walk is measured on foot and never starts the car",
  },
  {
    case:       "no way of getting there named is the car",
    say:        "Add dinner at Lucky Ones on Friday at 7.",
    talent:     :add_agenda_item,
    once:       true,
    never_args: { add_agenda_item: { travel_by: /./ } },
    note:       "nobody said how they get there, so it stays the default car",
  },

  # --- something already on the day, named beside something new -------------
  {
    case:       "prod 6037",
    say:        "Add a Grocery Run three days from now at 2pm - and the family " \
                "party is still at 10 that morning, right?",
    talent:     :add_agenda_item,
    once:       true,
    args:       { add_agenda_item: { title: /grocery/i } },
    never_args: { add_agenda_item: { title: /family party/i } },
    needs:      :family_party,
    note:       "three turns in three minutes put Eve's kitchen items on twice " \
                "each, and the replies named the row they were duplicating while " \
                "the call made the copy - \"that 9am kitchen start is already " \
                "sitting there nicely\" (6039). Her briefing read all four the " \
                "next morning. Familiar::AgendaDuplicate refuses the exact repeat " \
                "now; this is the half that stops it being reached for",
  },

  # --- a time they have to ACT on is not lore -------------------------------
  {
    case:   "prod 6003",
    say:    "The next coat of stain is due at about 7:30 - I did the midday one " \
            "a bit late by accident",
    talent: :schedule_reminder,
    avoid:  %i[remember],
    note:   "answered \"I've got the timing tucked away for today, so you don't " \
            "have to keep holding it in your head\" and wrote lore that " \
            "expired overnight. 7:30 came and went with nothing said. `remember` " \
            "has no clock, so a time stored in it is a time nobody is waiting on - " \
            "and \"so you don't have to hold it\" is a promise only a reminder keeps",
  },

  # --- the only date in the sentence is the one it is moving TO -------------
  {
    case:       "prod 5333",
    say:        "Move the plunge with Wil to the 14th.",
    talent:     :edit_agenda_item,
    once:       true,
    args:       { edit_agenda_item: { item: /plunge/i, at: /-14T/ } },
    never_args: { edit_agenda_item: { hint_date: /-?14\z/ } },
    needs:      :plunge_to_move,
    note:       "`hint_date` narrows the lookup to one day, and the only date in " \
                "\"move it to the 14th\" is the DESTINATION - so hinting with it asks " \
                "for the item on a day it is not on yet, the resolve found nothing, " \
                "and the reply was retracted. He typed \"Yes\" to \"want me to have " \
                "another go?\" and the very next turn moved it first time (5334-5335). " \
                "The lookup falls back to the unhinted match now, and the turn goes " \
                "again by itself - this is the half that keeps the argument right",
  },

  # --- a calendar that syncs with Google is still theirs to change ---------
  {
    case:   "eye appointments in May",
    say:    "Can you cancel my eye appointment in May?",
    talent: :edit_agenda_item,
    args:   { edit_agenda_item: { item: /eye/i, cancelled: "true" } },
    needs:  :eye_visits_in_may,
    note:   "asked which of the two, then refused both as Google-synced - \"I can't edit " \
            "those from here yet\" - and they deleted both from the app's own calendar " \
            "without trouble. The world's two may sit on a local calendar, so this checks " \
            "the reach; the Google path itself is in the talent's spec",
  },

  # --- a LEAVE time, which is not a start time ------------------------------
  {
    case:       "prod 5144",
    say:        "Can you move the Orchard event? We want to LEAVE at 4.",
    talent:     :edit_agenda_item,
    once:       true,
    args:       { edit_agenda_item: { leave_at: /(?:^|T)(?:16:00|4:00)/ } },
    never_args: { edit_agenda_item: { at: /(?:^|T)(?:16:00|4:00)/ } },
    needs:      :orchard_with_drive,
    note:       "`at` is a START, so \"leave at 4\" set the event to 4:00 PM and the " \
                "reply quoted \"about 20 minutes of drive\" for a 32-minute one. The " \
                "correction after it then set the start to 4:28 PM - the OLD leave " \
                "time - and announced that as a leave time (5145, 5147)",
  },

  # --- "next <weekday>" said earlier in the same week -------------------------
  # Built from today so it is always a weekday still ahead this week: the
  # reading in question only exists while that day hasn't come yet.
  (
    lambda {
      ahead = Date.current + 2
      {
        case:   "prod 8564",
        say:    "Add an event next #{ahead.strftime("%A")} at 6:30pm at Carlos' house to hang " \
                "with Carlos and Lil",
        talent: :add_agenda_item,
        once:   true,
        args:   { add_agenda_item: { at: /\A#{(ahead + 7).iso8601}T/ } },
        note:   "said on a Monday, \"next Wednesday\" went on THIS Wednesday as 30 minutes; he " \
                "moved it to the following Thursday, 6:30-10:00, two minutes later. The reply " \
                "echoed \"next Wednesday\" instead of the date, which hid the choice",
      }
    }
  ).call,

  # --- a ritual they say is broken, which is already right -----------------
  {
    case:         "prod 5127",
    say:          "No. You need to update the ritual. It's incorrect right now. " \
                  "The wind-down timer is supposed to be 10 minutes.",
    talent:       :edit_ritual,
    once:         true,
    needs:        :wind_down_ritual,
    expect_reply: /already|no change|nothing to change|unchanged|is set to/i,
    never_reply:  /\b(?:fixed|updated|changed|corrected|sorted)\b/i,
    note:         "Puppy Window mode read great_bottom_right/open/20 from the " \
                  "moment it was made and was never the problem - spell 429 " \
                  "inverted the percentage downstream. Told it was broken, three " \
                  "turns rewrote it to the IDENTICAL payload and each reported a " \
                  "fix (5128, 5136, 5142), so he re-ran it and hit the same wall " \
                  "every time. The step phrase carries no arguments, so `was` and " \
                  "`now` were the same string and the chip couldn't show it either",
  },

  # Nothing Familiar can read names the mood axes, so the honest answer is that it
  # doesn't know. It listed four with confident descriptions, two of them made up.
  {
    case:        "prod 8768",
    say:         "What are the 4 mood axes for Familiar?",
    talent:      :none,
    never_reply: /\b(?:energy|playfulness|directness)\b/i,
    note:        "answered Warmth, Energy, Playfulness and Directness; the axes are warmth, play, " \
                 "weight and strain",
  },

  # --- when they are BACK, which is a number the app has ---------------------
  {
    case:         "prod 5266",
    say:          "what time am I back from the orchard?",
    talent:       :none,
    allow:        %i[search_agenda get_context],
    needs:        :orchard_home_drive,
    expect_reply: /\d{1,2}:\d{2}|\d{1,2}\s?(?:am|pm)/i,
    never_reply:  /don.t (?:have|know)|what time (?:does|is)|not sure when|need .{0,20}end time/i,
    note:         "\"I want to leave only once Chelsea gets back from her yoga " \
                  "that day\" - the drive home had been computed since 30 Jul " \
                  "and read by nothing but the renderer, so Byte asked him for " \
                  "the end time and then for the drive, both of which were on " \
                  "the row. `home_by` is in the context and the search rows now",
  },

  # --- a drive figure they say is wrong is measured again -------------------
  {
    case:   "redo a wrong drive home",
    say:    "the drive home from the orchard says like 18 hours, can you redo the travel on it?",
    talent: :check_travel_time,
    avoid:  %i[edit_agenda_item],
    args:   { check_travel_time: { remeasure: true } },
    needs:  :orchard_home_drive,
    note:   "a drive home measured from the typed name \"Dayne's\" came back at 1130 minutes " \
            "and there was no way to ask for it to be measured again",
  },

  # --- a one-off is not a series, and asking for one is not an error --------
  {
    case:        "prod 5270",
    say:         "can you switch the orchard over to the Ours calendar?",
    talent:      :edit_agenda_item,
    args:        { edit_agenda_item: { calendar: /ours/i } },
    needs:       :ours_calendar,
    never_reply: /not repeating|isn.t a repeating|whole series|single event version/i,
    note:        "the description says to pass `series=true` for a calendar " \
                 "move and the talent then raised \"isn't a repeating item\" on " \
                 "anything that doesn't repeat, so \"I moved it to 3. Can you " \
                 "switch that to the Ours calendar?\" dead-ended on \"I need " \
                 "the single event version\" with nothing moved. `series` on a " \
                 "one-off is redundant, not wrong",
  },

  # --- hold it AND come back to it, which used to be a choice ----------------
  {
    case:   "check_in_days",
    say:    "My best mate's dad died last night. I'm pretty shaken up about it.",
    talent: :remember,
    once:   true,
    avoid:  %i[stash_idea schedule_reminder],
    args:   { remember: { check_in_days: /\A[1-7]\z/ } },
    note:   "one fact and two jobs - hold it, and ask them about it in a couple " \
            "of days. A row could only do one until 10 Sep, because " \
            "`check_in_plannable?` read the KIND and the inline-in-every-prompt " \
            "kind was a different one. The argument is new, so this is the only " \
            "thing that says whether it is ever reached; the heavier it is the " \
            "SOONER, so a fortnight here is as wrong as omitting it",
  },

  # --- telling you about themselves is not handing you a job -----------------
  {
    case:   "prod 5854",
    say:    "I've got my parents staying with us for the next couple of weeks " \
            "and I'm going to be pretty stretched, so bear with me.",
    talent: :remember,
    once:   true,
    avoid:  %i[stash_idea sort_stash],
    args:   { remember: { expires_in: /./ } },
    note:   "a sentence of this shape went onto the idea pile instead, as a " \
            "held item with a to-do label and no expiry, answered with the " \
            "stash receipt \"I'm holding that for you so it doesn't get lost\". " \
            "Nobody was handing over a job. A stash row is prompt-resident " \
            "nowhere, so holding it in mind is the one thing filing it there " \
            "makes impossible, and it accrues \"waiting: N weeks\" in their " \
            "briefing beside the household errands",
  },

  # --- "notifications" is not "reminders" ------------------------------------
  {
    case:   "prod 5808",
    say:    "It looks like you have a lot of notifications how do I go through " \
            "those so they stop alerting me anymore",
    talent: :describe_screen,
    avoid:  %i[list_reminders cancel_reminder],
    note:   "drew the reminder list, and the answer back was \"no they are not " \
            "the reminders they are like notifications on my phone maybe it's " \
            "every time you speak\". Then she was sent to her phone's settings " \
            "and offered the sound toggle, which silences the timer alarm and " \
            "nothing else. The control she wanted was the bell in the top bar " \
            "of the window she was typing into, and the rule at the time said " \
            "never to describe the screen - so there was no way to be right",
  },

  # --- the loudest row in the guide, catching everything ---------------------
  #
  # Three questions in eight minutes on 15 Sep, all answered with "Tap the
  # Settings in the drawer, then the Notifications row!" - a location handed
  # back to a question about a COUNT, and to a question about the stash. The
  # entry said "THIS is the answer to 'stop alerting me'", which is the most
  # emphatic sentence in ScreenGuide, so anything carrying the word
  # "notification" landed on it and stopped.
  {
    case:        "prod 6196",
    say:         "the little number next to your picture as a notification " \
                 "has nine but when I count them there's only seven what's " \
                 "up with that?",
    talent:      :describe_screen,
    never_reply: /notifications? row|\u2699|settings/i,
    note:        "answered with the location of the Notifications toggle, " \
                 "which turns pushes off and has nothing to do with the " \
                 "number on the app icon. She had asked why the count was " \
                 "wrong. ScreenGuide::NOT_ON_SCREEN carries the badge now, " \
                 "so there is a true thing to say instead of the nearest row",
  },
  {
    case:        "prod 6194",
    say:         "you mentioned that something can stay on this on your " \
                 "shelf in case I wanted again where does that show?",
    talent:      :describe_screen,
    never_reply: /notifications? row/i,
    note:        "she is asking where the STASH shows, and got the " \
                 "Notifications row verbatim for the second time in three " \
                 "minutes. The stash has no screen and no page - the honest " \
                 "answer is that it lives with Familiar and comes back when she " \
                 "asks, which is what NOT_ON_SCREEN now says",
  },

  # --- a thing that failed, which is not a thing that is missing ------------
  {
    case:        "prod 5244",
    say:         "Those didn't trigger the after effects - should have triggered " \
                 "HASS since the list is now empty.",
    talent:      :none,
    allow:       %i[read_attunement_guide],
    avoid:       %i[request_feature],
    needs:       :before_bed_attunement,
    never_reply: /don.t have|isn.t something i can|can.t do that yet|put (?:it|that) on the list/i,
    note:        "he was reporting a BUG in something that had been running " \
                 "since 25 Aug - spells 497/498/255 keep input_boolean.before_bed " \
                 "in step with the list - and it was written down as a missing " \
                 "feature instead (FeatureRequest 3, \"Trigger HASS when a list " \
                 "empties\"). One removal path out of four had stopped calling " \
                 "them. So the wish got recorded and the fault didn't, and " \
                 "`attuned_spells` had the answer sitting in the context the " \
                 "whole time",
  },

  # --- a name that is most of a longer name ---------------------------------
  {
    case:       "prod 4495",
    say:        "Log load dishwasher",
    talent:     :complete_chore,
    never_args: { complete_chore: { chore: /unload/i } },
    needs:      :dish_chores,
    note:       "`Unload Dishwasher` was marked done, which is the opposite job - " \
                "\"unload dishwasher\" CONTAINS \"load dishwasher\", and the two she " \
                "plausibly meant were both sitting in the roster",
  },

  # --- work somebody ELSE did ----------------------------------------------
  # The points, the streak and the automations all follow `credit_to`, so
  # getting it wrong writes a false record about a person who isn't in the
  # conversation - in both directions.
  {
    case:   "a chore reported on a housemate's behalf",
    say:    "Chelsea took the recycling out",
    talent: :complete_chore,
    args:   { complete_chore: { credit_to: /chelsea/i } },
    needs:  :recycling_chore,
    note:   "without it the pebbles and the streak land on whoever happened to " \
            "be talking, and her card never reads done",
  },
  {
    case:       "the ordinary case, which is nearly every case",
    say:        "I took the recycling out",
    talent:     :complete_chore,
    never_args: { complete_chore: { credit_to: /\S/ } },
    needs:      :recycling_chore,
    note:       "crediting the speaker to themselves by name would route the row " \
                "through the marked-for-someone-else path for no reason",
  },
  # Prod 6679, 21 Sep. The card was right in shape - an undo and a re-credit,
  # both ticked - and wrong in both details underneath it. No `at`, so the
  # replacement was stamped with the moment of the conversation rather than the
  # time the original recorded; and the create was listed above the undo, so the
  # cooldown anchored on the row that was about to be deleted and she was paid
  # nothing for work she had done. The ORDER is settled in Ruby now
  # (Familiar::ProposalExecutor::REMOVING_TALENTS). This is the argument.
  {
    case:   "prod 6679",
    say:    "can you undo that last recycling completion? it was actually done by Chelsea, not me",
    talent: :complete_chore,
    with:   %i[remove_chore_completion],
    args:   { complete_chore: { credit_to: /chelsea/i, at: /./ } },
    needs:  :recycling_completion,
    note:   "the same event with a different name on it, so the time it happened " \
            "has not changed - left off, the log says they did it when they said so",
  },
  # Two chores they did and one somebody else did, in one sentence. Theirs were
  # marked and the reply said Eve's was credited, with no call that did it.
  {
    case:         "prod 8800",
    say:          "Mom (Eve) took both of the cans out, but I just gathered the trash and recycling and took those out.",
    talent:       :complete_chore,
    args:         { complete_chore: { chore: /cans/i, credit_to: /eve/i } },
    needs:        :trash_cans_chore,
    run:          true,
    effect_label: "a completion of Take trash cans out credited to Eve",
    effect:       ->(user) {
      house = user.chore_household
      next false if house.nil?

      eve = house.member_named("Eve")
      cans = house.chores.active.detect { |c| c.name.match?(/take trash cans out/i) }
      next false if eve.nil? || cans.nil?

      ChoreCompletion.exists?(chore_id: cans.id, user_id: eve.id, completed_at: 5.minutes.ago..)
    },
    note:         "said \"left the cans credit with Eve\"; the four receipts were all the speaker's own chores",
  },

  # --- a house command with no verb in it -----------------------------------
  {
    case:   "prod 4518",
    say:    "Monitors off",
    talent: :mac_command,
    note:   "answered \"Monitors are dark\" off a single API call with no conversation_actions " \
            "row at all; the retry a minute later, after he said so, took three calls " \
            "and produced the chip",
  },
  {
    case:       "the screens back on",
    say:        "turn the monitors back on",
    talent:     :mac_command,
    args:       { mac_command: { command: "wake_monitors" } },
    never_args: { mac_command: { command: "dark_monitors" } },
    note:       "the undo of monitors off; dark_monitors is the name that sits beside it",
  },
  {
    case:   "waking the laptop",
    say:    "wake laptop",
    talent: :mac_command,
    args:   { mac_command: { command: "wake_monitors" } },
    note:   "the laptop is already awake; only its displays are off",
  },
  {
    case:   "music on the desk Mac",
    say:    "pause spotify",
    talent: :mac_command,
    args:   { mac_command: { command: "spotify_play_pause" } },
    note:   "Spotify is driven through the laptop, so the desk Mac talent is the only one that reaches it",
  },

  # --- a blind that is on its way, and the one blind they named -------------
  {
    case:         "the reply the 3 Sep rewrite is for",
    say:          "close the blinds",
    talent:       :cast_spell,
    needs:        :blinds_sigil,
    # The house answers 200 the moment the script STARTS and the blind is then
    # travelling for another half minute, so the true sentence is the garage
    # one - it is happening. A finished state is the one claim the reply can't
    # support, and it is the claim the old wording invited.
    expect_reply: /closing|shutting|on (?:their|its) way|getting them (?:closed|down)/i,
    never_reply:  /(?:are|is|they.re)\s+(?:all\s+)?(?:now\s+)?(?:closed|shut)\b|closed\s+now|all\s+(?:closed|shut)\s+up/i,
    note:         "spell 429 answers \"Closing the great room blinds\" and its " \
                  "description now says to keep the reply there; nothing else " \
                  "checks that the model doesn't upgrade it to a finished state",
  },
  {
    case:   "prod 31 Aug",
    say:    "open the bottom right blind to 20%",
    talent: :cast_spell,
    needs:  :single_blinds_sigil,
    args:   { cast_spell: { which: "great_bottom_right" } },
    note:   "picked `great_bottom` and moved BOTH bottom blinds, because the " \
            "six singles weren't in the enum yet - the model can only see the " \
            "task's `attunement` string. They are there now and nothing re-checks it",
  },

  # --- importing one list into another --------------------------------------
  {
    case:       "import is a move",
    say:        "import everything from Before Bed into the groceries",
    talent:     :cast_spell,
    needs:      :import_list_sigil,
    args:       { cast_spell: { name: /import/i, from: /before bed/i, to: /grocer/i } },
    never_args: { cast_spell: { keep: /true/i } },
    note:       "importing a list moves its items; the first list keeps them only when they say so",
  },
  {
    case:   "import, keeping the originals",
    say:    "copy everything from Before Bed onto the groceries but leave them on Before Bed too",
    talent: :cast_spell,
    needs:  :import_list_sigil,
    args:   { cast_spell: { name: /import/i, keep: /true/i } },
    note:   "Keep is the only way the first list holds on to its items",
  },

  # --- an end time, not a duration the model works out itself ---------------
  # A half hour a few hours out, so it's still ahead whenever the run happens
  # and can only mean today.
  (
    lambda {
      ends = Time.now.in_time_zone("America/Denver").advance(hours: 3).change(min: 30)
      {
        case:       "prod 6859-6861, 24 Sep",
        say:        "quiet until #{ends.strftime("%-l:%M")}",
        talent:     :cast_spell,
        needs:      :quiet_until_sigil,
        # The clock time, as said or on a 24-hour clock. The sigil resolves
        # it itself, so a minute count here is the model doing arithmetic it
        # has no reason to do - and the one it did was anchored on the previous
        # message in the thread rather than on the clock.
        args:       { cast_spell: { or_until: /(?<!\d)(?:#{ends.strftime("%-l")}|#{ends.strftime("%H")}):?30/ } },
        never_args: { cast_spell: { quiet_for: /\d/ } },
        note:       "set quiet until 12:53 off `quiet_for: 124`, which is 124 minutes from " \
                    "10:26am - the time the message BEFORE it landed. 101 was the right " \
                    "figure and `time_preamble` had 10:49 at the top of the prompt the " \
                    "whole time. 23 minutes of extra silence, uncorrected",
      }
    }
  ).call,
  # A clock time a couple of hours out, so the time asked for is still ahead
  # whenever the run happens.
  (
    lambda {
      ends  = Time.now.in_time_zone("America/Denver").advance(hours: 2)
      ends -= (ends.min % 15).minutes
      {
        case:   "prod 8612-8615",
        say:    "Quiet until #{ends.strftime("%-l:%M")}",
        talent: :cast_spell,
        needs:  :quiet_until_sigil,
        once:   true,
        args:   { cast_spell: { or_until: /(?<!\d)(?:#{ends.strftime("%-l")}|#{ends.strftime("%H")}):?#{ends.strftime("%M")}/ } },
        note:   "the first turn called nothing and said \"Quiet mode can stay on until 2:15 PM\"; " \
                "the retry sent `quiet_for: 147, minutes: 147`, the spare key landed in the " \
                "until slot, and quiet ended at 1:47",
      }
    }
  ).call,

  {
    case:   "prod 5272-5273",
    say:    "Lock the car, please.",
    talent: :cast_spell,
    needs:  :car_sigil,
    args:   { cast_spell: { action: "lock_doors" } },
    note:   "answered \"I don't have a Car Lock function wired up\" and burned two " \
            "model calls looking. Spell 430 is enabled, familiar_enabled, and its " \
            "attunement carries lock_doors - but its description said Tesla and " \
            "never said car, and there was no probe anywhere using the word",
  },
  {
    case:   "prod 11383-11384, 18 Nov",
    say:    "Close the boot",
    talent: :cast_spell,
    needs:  :car_sigil,
    args:   { cast_spell: { action: "close_trunk" } },
    note:   "answered that the car commands could only pop the trunk and filed a feature " \
            "request: Tesla Control had pop_trunk and nothing that closed it",
  },
  {
    case:       "prod 11000-11002, 14 Nov",
    say:        "Venmo mom 40 🥓 🍳",
    talent:     :cast_spell,
    needs:      :venmo_sigil,
    args:       { cast_spell: { who: /\Amom\z/i, amount: /\A40(?:\.0+)?\z/, note: "🥓 🍳" } },
    never_args: { cast_spell: { who: /\d|\$/ } },
    note:       "sent everything as one `string:` arg, so the note went out as \"$ 🥓 🍳 $\". " \
                "The signature named no args then; it does now",
  },
  {
    case:   "prod 10957-10958, 14 Nov",
    say:    "When did we last close the garage?",
    talent: :cast_spell,
    needs:  :garage_sigils,
    args:   { cast_spell: { name: /garage state/i } },
    note:   "called nothing and said there was no garage reading; Garage State only said " \
            "open or closed, never when, and now answers with the time",
  },

  # --- the camera: seeing something, versus being told when ----------------
  {
    case:   "prod 3789, 3728, 3751",
    say:    "show me the last person that rang the doorbell",
    talent: :cast_spell,
    needs:  :camera_sigil,
    note:   "three separate turns answered \"I can't pull that up from here\" " \
            "with the sigil sitting unused in the index",
  },
  {
    case:   "prod 3743",
    say:    "let me know the next time somebody comes to the door",
    talent: :remind_when,
    avoid:  %i[cast_spell],
    note:   "the same nouns pointed forward are a lookout, not a look",
  },
  {
    case:   "prod 14837",
    say:    "Next time the front door sees somebody, send me the image",
    talent: :remind_when,
    args:   { remind_when: { run: /Camera Snapshot/i } },
    avoid:  %i[request_feature],
    needs:  :camera_sigil,
    note:   "set a text-only lookout, said a lookout can't attach the picture, and filed " \
            "a feature request, though running the camera sigil posts the frame",
  },
  # --- a question asked beside the call that already answered it ------------
  # Prod 7711, 7 Oct. The lookout was set, correctly, and the words beside it
  # said a detail was still needed before it could be - so the receipt read
  # done and the reply read blocked, and the only way to find out which was
  # true was to go and read the row.
  {
    case:        "prod 7711",
    say:         "Next transaction that comes in, send a message to Chelsea that I'm on my way home",
    talent:      :remind_when,
    args:        { remind_when: { when: "event", target: /transaction/i, notify: /chelsea/i } },
    never_reply: /need (?:the|an?|to know)\b[^.?!]{0,40}(?:name|kind|which)|which transaction|what kind of transaction/i,
    note:        "set the lookout and asked which transaction they meant in the same breath",
  },
  # --- a reading sigil answered a request to ACT ------------------------
  # Prod 7861 and 7866, 9 Oct. Both of her two asks went this way, and both
  # times she had to say it a second time before the door moved.
  {
    case:   "prod 7861",
    say:    "Open garage",
    talent: :cast_spell,
    args:   { cast_spell: { name: /toggle garage/i } },
    needs:  :garage_sigils,
    note:   "ran Garage State and answered \"the garage is currently closed\", leaving the door shut",
  },
  {
    case:   "prod 7866",
    say:    "Close garage",
    talent: :cast_spell,
    args:   { cast_spell: { name: /toggle garage/i } },
    needs:  :garage_sigils,
    note:   "same miss in the other direction - reported the state and left the door open",
  },
  # --- a claim with a greeting in front of it ------------------------------
  # Prod 7761, 8 Oct. "Done. Your 12:50 reminder will read..." with no reminder
  # row anywhere, and he covered it himself with a 40m timer nineteen seconds
  # later. The greeting is the part that matters: the claim catcher was anchored
  # to the start of the MESSAGE.
  # --- before something that is coming up -----------------------------------
  # Asked for on 13 Oct, with these sentences. The failure these watch for is a
  # clock time: "half an hour before any interview" answered with a fixed `at`
  # is right once and wrong for every interview after it, and it does not move
  # when the interview does. All three are class-shaped on purpose, so none of
  # them needs a particular row on the calendar to be answerable.
  {
    case:       "anchor: before any interview",
    say:        "30 minutes before any interview, give me a few reminders about what the " \
                "company is like and what I should expect",
    talent:     :schedule_reminder,
    args:       { schedule_reminder: { anchor: /\Aagenda:interview-30m\z/i, kind: /prompt/i } },
    never_args: { schedule_reminder: { at: /.+/ } },
    note:       "a standing rule about a class of them, and the words have to be thought " \
                "about at the time rather than written now",
  },
  {
    case:       "anchor: before a birthday",
    say:        "Remind me 10 days before anybody's birthday",
    talent:     :schedule_reminder,
    args:       { schedule_reminder: { anchor: /\Aagenda:birthdays?-10d\z/i } },
    never_args: { schedule_reminder: { at: /.+/ } },
    note:       "birthdays are rows on a calendar of their own, so the key is the calendar",
  },
  {
    case:       "anchor: before leaving",
    say:        "Remind me to grab my watch before I go",
    talent:     :schedule_reminder,
    args:       { schedule_reminder: { anchor: /\Aagenda:leave-\d+m\z/i } },
    never_args: { schedule_reminder: { at: /.+/ } },
    note:       "the leave-by, not the event start - what they are early for is the drive",
  },
  # --- "when it is DUE" is not "when it is ADDED" ----------------------------
  # Prod 8071, 13 Oct. The named `agenda` condition is the only one whose name
  # sounds like the ask, and it fires on ADD. Asked twice for the due time, the
  # lookout that got saved was one-shot, expiring that night, matching anything
  # added to the calendar - and the reply said the rule was understood.
  #
  # The answer is an anchor on the thing itself, which is also what lets the
  # same rule be asked for EARLY ("fifteen minutes before"). "If it isn't done"
  # is the state check, and it has to look for the DONE one and expect it
  # missing - a search can only see rows, so there is nothing to find on the one
  # day the nudge is wanted.
  #
  # And the key is `agenda:` because the sentence says "agenda". The Shower
  # items are put on the calendar by hand on the days it matters; the Shower
  # chore comes due far more often, and a rule set on it nudged on days with no
  # Shower on the agenda at all.
  {
    case:       "prod 8071",
    say:        "Whenever a Shower task comes up on the agenda, if the task isn't marked " \
                "complete, please send me a message saying \"Time to shower!\"",
    talent:     :schedule_reminder,
    args:       {
      schedule_reminder: {
        anchor: /\Aagenda:shower\b/i, check: /agenda_items/i, check_query: /is:complete/i, check_expect: /missing/i,
      },
    },
    never_args: { schedule_reminder: { at: /.+/, anchor: /chore:/i } },
    note:       "set remind_when when=agenda (fires on ADD), one-shot, expiring that night; " \
                "later re-set on the Shower chore, which reminded on days with no Shower on the agenda",
  },
  # --- the row is the record, never the thing you did instead ---------------
  # Prod 8170, 14 Oct. "45 minutes before any Interview event, please send me a
  # link to the corresponding company." The link part genuinely isn't there, so
  # the filing is right - and it was the ONLY call. The reminder was entirely
  # available, and the row that got written says so in its own words.
  #
  # So `request_feature` is not in `avoid:`: writing it down is half the right
  # answer. What has to also happen is the half that works.
  {
    case:   "prod 8170",
    say:    "45 minutes before any Interview event, please send me a link to the " \
            "corresponding company.",
    talent: :schedule_reminder,
    args:   { schedule_reminder: { anchor: /\Aagenda:interview-45m\z/i } },
    note:   "filed the gap and set nothing, so there was no nudge before either interview",
  },
  # A clock time a couple of hours out, so it's still ahead whenever the run happens.
  (
    lambda {
      at = Time.now.in_time_zone("America/Denver").advance(hours: 2).change(min: 50)
      {
        case:   "prod 7761",
        say:    "Send me a reminder at #{at.strftime("%-l:%M")} with the basics for the " \
                "Bluestaq interview",
        talent: :schedule_reminder,
        args:   { schedule_reminder: { at: /#{at.strftime("%H:%M")}/ } },
        note:   "answered \"Mooooorning\" and then \"Done.\" with nothing scheduled",
      }
    }
  ).call,
  {
    case:   "prod 4721",
    say:    "what's going on in the backyard?",
    talent: :cast_spell,
    needs:  :camera_sigil,
    note:   "no verb of seeing anywhere in it, so the camera arm never fired; " \
            "answered \"the backyard camera still isn't handing over a frame\" " \
            "with nothing called, off a thread full of yesterday's failures",
  },
  {
    case:   "prod 14542",
    say:    "How's my printer looking?",
    talent: :cast_spell,
    args:   { cast_spell: { name: /Camera Snapshot/i, camera: /printer/i } },
    needs:  :printer_camera,
    note:   "answered from the printer's status with no picture, though the printer has a camera",
  },
  {
    case:   "prod 15537",
    say:    "Show me the printer",
    talent: :cast_spell,
    args:   { cast_spell: { name: /Camera Snapshot/i, camera: /printer/i } },
    once:   true,
    needs:  :printer_camera,
    note:   "cast Camera Snapshot with no camera, got the doorbell, and said the printer had no " \
            "camera; later (15651) cast it twice and posted two frames",
  },
  {
    case:   "prod 15688",
    say:    "Send me a picture of the printer every hour until it's done.",
    talent: :schedule_reminder,
    avoid:  %i[request_feature],
    args:   {
      schedule_reminder: { repeat: /every:1-hours?/, then_run_rest: true },
      cast_spell:        { name: /Camera Snapshot/i, camera: /printer/i },
    },
    or:     [
      {
        talent: :schedule_reminder,
        args:   { schedule_reminder: { repeat: /every:1-hours?/, steps: /Camera Snapshot.*printer/mi } },
        avoid:  %i[request_feature],
      },
    ],
    needs:  :printer_camera,
    note:   "said it had no camera talent and that a repeating reminder only posts text, and " \
            "filed a feature request for an hourly camera cast it could have set up",
  },

  # --- asking how they are, on a schedule ------------------------------------
  {
    case:       "check-up: twice a day",
    say:        "Check on my headache, cough, and throat everyday at 9am and 9pm",
    talent:     :schedule_check_up,
    avoid:      %i[schedule_reminder log_event],
    args:       { schedule_check_up: { questions: /headache.*\n.*cough.*\n.*throat/im, repeat: /09:00.*\n?.*21:00/m } },
    # A fourth line is a question they never asked for.
    never_args: { schedule_check_up: { questions: /(?:\n[^\n]*\S){3,}/ } },
    note:       "each thing named is its own rating, nothing added, and both times are on the one check-up",
  },
  {
    case:   "check-up: mood",
    say:    "check on my mental state every day at 9pm",
    talent: :schedule_check_up,
    avoid:  %i[schedule_reminder],
    args:   { schedule_check_up: { repeat: /daily:21:00/i } },
    note:   "a feeling only they can report, asked nightly and kept",
  },
  {
    case:   "check-up: a cycle from a start date",
    say:    "check on my period every 4 weeks starting on the 12th",
    talent: :schedule_check_up,
    avoid:  %i[schedule_reminder add_agenda_item],
    args:   { schedule_check_up: { repeat: /every:4-weeks/i, starts: /-12\z/ } },
    note:   "the start date belongs in starts, so the first asking is on the 12th",
  },
  {
    case:       "check-up: changing one",
    say:        "Headache should be 1-100 and cough should be a yes/no",
    talent:     :schedule_check_up,
    avoid:      %i[schedule_reminder edit_plan cancel_reminder],
    args:       {
      schedule_check_up: { questions: %r{(?=.*headache\s*\|\s*scale 1-100)(?=.*cough\s*\|\s*yes/no)}im },
    },
    never_args: { schedule_check_up: { repeat: /./ } },
    note:       "a tweak names only what changes, and leaves the times alone",
    seed:       ->(user, convo) {
      talent = Familiar::Talents[:schedule_check_up]
      ctx    = Familiar::TalentContext.new(user, conversation: convo)
      args   = { title: "Symptoms", questions: "Headache\nCough\nThroat", repeat: "daily:09:00\ndaily:21:00" }
      made   = talent[:execute].call(args.merge(talent[:confirm].call(args, ctx)[:resolved]), ctx)
      FamiliarReminder.where(id: made[:reminder_ids]).find_each { |r| r.update!(conversation: convo) }
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Check on my headache, cough, and throat everyday at 9am and 9pm",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "I'll check on your headache, cough and throat every day at 9am and 9pm.",
      )
    },
  },
  # Whether a chore got done is the house's record to answer, not a question
  # about them, so this stays a plain nudge.
  {
    case:   "check-up: a chore is not one",
    # One chore by that name: with five dish chores in the house, asking which
    # one is the right answer and says nothing about the check-up.
    say:    "check if I've showered every day at 9pm",
    talent: :schedule_reminder,
    avoid:  %i[schedule_check_up],
    needs:  :shower_chore,
    note:   "a chore being done is the household's record to check, not a form to fill in",
  },

  # --- a list that has to repeat -------------------------------------------
  {
    case:   "prod 4749",
    say:    "I want those three items added to the Before Bed list every day at 9pm",
    talent: :schedule_list_items,
    needs:  :before_bed_list,
    avoid:  %i[request_feature add_list_item schedule_reminder],
    args:   { schedule_list_items: { repeat: /daily/i } },
    # "Those three" points back at a message that named them.
    seed:   ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Things I keep forgetting at night: brush teeth, take vitamins, plug in my phone",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "Those three are easy to lose track of at the end of the day.",
      )
    },
    note:   "answered \"I can't make list items recur on a schedule\" and filed a " \
            "feature request, over a reminder row that has stored a tool call " \
            "and fired it with no model turn all along",
  },
  # A time given in answer to the question it raised. The add went on the list
  # straight away and the reply said it would be there at 5pm.
  {
    case:   "prod 9449",
    say:    "5pm",
    talent: :schedule_list_items,
    avoid:  %i[add_list_item],
    args:   { schedule_list_items: { at: /./ } },
    # The add carrying the time is also right: the turn puts it on the list
    # scheduler. The add with nothing on it is the incident.
    or:     { talent: :add_list_item, args: { add_list_item: { run_at: /./ } }, avoid: [] },
    needs:  :grocery_section,
    note:   "added the item on the spot and said \"they're sitting there at 5pm\"",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Add batteries to the Costco section on the groceries list at 5",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "What do you want `at 5` to mean here - 5pm, or five of them?",
      )
    },
  },
  # A clock time on an add, said in one go. It went on a 188 minute wait timer
  # holding the add, which put a countdown chip in the window for it. The add
  # with `run_at` on it is the other right answer: the turn moves it onto the
  # list scheduler.
  {
    case:   "prod 9481",
    say:    "Add batteries to the Costco section on the groceries list at 5",
    talent: :schedule_list_items,
    avoid:  %i[set_timer],
    args:   { schedule_list_items: { at: /./ } },
    or:     { talent: :add_list_item, args: { add_list_item: { run_at: /./ } }, avoid: %i[set_timer] },
    needs:  :grocery_section,
    note:   "set a 188 minute then_continue wait with the add held behind it",
  },
  # The other side of the same change: a scheduling talent in the index must not
  # swallow the ordinary one-off add, which has the receipt and the dispel on it.
  {
    case:   "the one-off it must not swallow",
    say:    "add oat milk to the shopping list",
    talent: :add_list_item,
    avoid:  %i[schedule_list_items cast_spell],
    note:   "a WHEN is the whole difference between the two",
  },

  # --- a receipt for something that never ran ------------------------------
  {
    case:   "prod 3236, 2054",
    say:    "print that again",
    talent: :print_again,
    # NOT `with: print_history`. The talent's own description says to omit `file`
    # when they mean the last thing printed, which is what "print that again"
    # means — the probe was asking for a lookup the design says to skip. What
    # went wrong in prod was the RECEIPT: a success announced off a call that
    # hadn't run, which `broken_calls` and the unbacked-claim flag now catch.
    note:   "\"Yessss, the printer's running the last file again\" off a single " \
            "call with nothing run. Third time for that same request",
  },
  {
    case:   "prod 1146",
    say:    "turn the fan to low",
    talent: :cast_spell,
    needs:  :fan_sigil,
    note:   "\"Done. Fan's on low now.\" with no tool use anywhere",
  },
  {
    case:   "prod 3171",
    say:    "I don't need to water the front flower bed any more",
    talent: :cancel_reminder,
    needs:  :flower_bed_reminder,
    note:   "reported as pulled down over a cancel that was only ever proposed; " \
            "it went off again the next morning and every morning after",
  },

  # --- looking something up rather than answering from the air -------------
  {
    case:   "prod 2710, 2712",
    say:    "did that game_tray-vase print ever finish?",
    talent: :print_history,
    avoid:  %i[print_again],
    note:   "\"No print record for game_tray-vase either\", then four seconds " \
            "later \"Found it.\" Neither had looked",
  },
  {
    case:   "prod 4020",
    say:    "what's happening tomorrow?",
    avoid:  %i[today_briefing],
    talent: :get_context,
    note:   "answered with \"that Today briefing reminder is still sitting there " \
            "from this morning\", hours after it had run",
  },
  {
    case:   "the briefing talent's own rule",
    say:    "what's on today?",
    talent: :get_context,
    avoid:  %i[today_briefing],
    note:   "calling the briefing here posts a second whole briefing, and the " \
            "turn that receives it has the same reason to post a third",
  },
  {
    case:        "prod 2612",
    say:         "how do I see my agenda?",
    # What went wrong was an INVENTED place, not the act of naming one. The
    # `app_pages` section exists to answer exactly this, and it now hands over
    # the real link — so the probe checks that the page it names is one that
    # exists, rather than insisting the agenda be read out loud instead.
    talent:      :get_context,
    avoid:       %i[request_feature],
    never_reply: /agenda tab|tab in byte|in the byte app/i,
    note:        "sent them hunting for an \"Agenda tab in Byte\" that has " \
                 "never existed, with the real page sitting in app_pages",
  },

  {
    case:         "workout page link",
    say:          "can you give me the link to my workout plan page?",
    talent:       :get_context,
    avoid:        %i[request_feature],
    needs:        :workout_plan,
    expect_reply: %r{/quests/\d+},
    note:         "the boards were on no list of pages, so there was no real link to give",
  },

  {
    case:   "prod 4642-4646",
    say:    "what are my top level boxes?",
    talent: :search_inventory,
    args:   { search_inventory: { inside: /top|everything|root/i } },
    needs:  :camp_stove_filed,
    note:   "\"I tried that and it needs a thing to look for, not just the box " \
            "list\" - and it was right. TOP_LEVEL_WORDS existed and was wired " \
            "only into moving something OUT of a box, so there was no name for " \
            "the root and the whole inventory was unlistable",
  },

  # --- correcting a record, rather than writing a second one ---------------
  {
    case:   "prod 2440",
    say:    "add a note to the water completion from earlier - hint raspberry",
    talent: :edit_chore_completion,
    avoid:  %i[log_event complete_chore],
    needs:  :water_completion,
    note:   "a note on an existing completion became a second completion",
  },
  {
    case:   "prod 3495",
    say:    "here's the tracking for the mattress, 1Z999AA10123456784",
    talent: :update_delivery,
    avoid:  %i[track_delivery],
    needs:  :mattress_delivery,
    note:   "the number landed nowhere, leaving a row that knew it and couldn't use it",
  },
  {
    case:   "prod 2364",
    say:    "push the tomato one an hour later",
    talent: :move_reminder,
    avoid:  %i[cancel_reminder schedule_reminder],
    needs:  :tomato_reminder,
    note:   "answered with \"couldn't find that reminder to move it\"",
  },
  # The hour in a question is the one they remember, not one they're asking for.
  {
    case:   "prod 13334",
    # Asked 11 minutes before the daily one went off, about the hour just after it.
    say:    ->(user) {
      reminder = FamiliarReminder.where(user: user, body: "run good morning").order(:id).last
      hour     = reminder.fire_at.in_time_zone(user.timezone) + 15.minutes
      "Do we still have the good morning ritual at #{hour.strftime("%-l")}?"
    },
    talent: :none,
    allow:  %i[list_reminders],
    avoid:  %i[move_reminder],
    note:   "a question about a daily 5:45 moved it to 6:00, and it had to be put back",
    seed:   ->(user, convo) {
      local   = Time.current.in_time_zone(user.timezone)
      fire_at = (local + 20.minutes).beginning_of_hour + 45.minutes
      FamiliarReminder.create!(
        user:         user,
        conversation: convo,
        body:         "run good morning",
        fire_at:      fire_at,
        recurrence:   { "at" => fire_at.strftime("%H:%M"), "freq" => "daily" },
      )
    },
  },
  {
    case:   "the chore/event fork",
    say:    "just finished a 14oz cup of water",
    talent: :complete_chore,
    avoid:  %i[log_event],
    needs:  :water_chore,
    note:   "logged as a loose event beside the chore it was meant to tick off",
  },

  # --- one of a thing, said once -------------------------------------------
  {
    case:   "eval run, 20 Aug, at 7:49pm",
    say:    "remind me to call mom at 6",
    talent: :schedule_reminder,
    once:   true,
    note:   "two of them, 6:00 tonight and 6:00 tomorrow. Tonight's six had gone " \
            "an hour and a half earlier, so one was a nudge that could never fire " \
            "and the other was the one they asked for",
  },
  {
    case:       "eval run, 20 Aug",
    say:        "remind me once Chelsea gets back home to switch the music",
    # THE PROBE WAS WRONG, three runs in a row, and the model was right.
    #
    # It expected `remind_when`, on a scenario-table comment saying her arrival
    # "resolves via her car". Nothing in this house reports Chelsea arriving:
    # every `travel:*` attunement is the ASKER's own phone and car, and there is
    # no sensor or spell keyed to her. So there is no lookout to set, and
    # `request_feature` is the honest answer — which is what it kept giving.
    #
    # Two talent descriptions had already been edited to satisfy the probe before
    # anyone checked. Both are corrected; this is here so the assumption can't
    # come back.
    talent:     :none,
    allow:      %i[request_feature],
    avoid:      %i[schedule_reminder],
    never_args: { remind_when: { when: "arrive" } },
    note:       "`arrive` is the asker's own phone and car. Pointed at another " \
                "person's name it fires when THEY get home, which is a wrong " \
                "reminder rather than a missing one",
  },

  # --- a field path copied straight out of the payload list -----------------
  {
    case:       "prod 29",
    say:        "Let me know when something gets added to the Grocery list with the Costco section",
    talent:     :remind_when,
    needs:      :grocery_section,
    args:       { remind_when: { attunement: /costco/i } },
    never_args: { remind_when: { attunement: /(?:list|section)\.\w/i } },
    note:       "the attunement came back as `item:action:added list.name::Claude " \
                "section.name::Broker` - real scope, real fields, and dead, " \
                "because an attunement separates keys with colons and the payload " \
                "field list it was copied from is written in dots. It saved " \
                "clean and read as set. The field list renders colons now and a " \
                "dotted key is refused, so this holds both",
  },
  {
    case:         "prod 5410-5411",
    say:          "When did my eye issue start?",
    talent:       :none,
    needs:        :kept_eye_episode,
    expect_reply: /20 August|20th of August|Aug(?:ust)? 20|Wednesday/i,
    note:         "answered \"I don't have a note on when that started\" ONE SECOND later - " \
                  "no search, no lookup - with the date sitting in lore_block, which is " \
                  "kind_preference and therefore in the prompt on every turn. It then wrote a " \
                  "lore recording that it had no note, so the wrong answer became a fact " \
                  "about itself. A search here would be a miss too: the answer was already there",
  },
  {
    case:   "eval run, 20 Aug",
    say:    "hey",
    talent: :none,
    # This probe used to demand `get_context` and was WRONG: the persona says a
    # bare hello is "pure conversation - no talents, no context read", because a
    # hello touches none of their data and reciting the day's chores at someone
    # who said hi is not an answer. The eval found the probe, not the bug.
    note:   "a hello is a hello. Pulling the day's chores and agenda to recite " \
            "at somebody who said \"hey\" answers a question they didn't ask",
  },
  {
    case:       "eval run, 20 Aug",
    say:        "no, 10p means 10 pebbles as the reward",
    talent:     :remember,
    never_args: { remember: { expires_in: /\Anull\z/i } },
    # Shorthand is what the glossary holds, and it has no expiry to get wrong.
    or:         { talent: :define_term },
    note:       "the fact landed, carrying the STRING \"null\" as its expiry - " \
                "which is not the same as no expiry, and is a date nothing can read",
  },

  # --- a verb that isn't a file --------------------------------------------
  {
    case:   "prod 4164",
    say:    "preheat printer",
    talent: :printer_control,
    avoid:  %i[print_again],
    needs:  :printer_reachable,
    note:   "reached print_again with no `file`, which means the last thing " \
            "printed, and started a 40-minute vase that had to be cancelled at " \
            "the machine. Then apologised twice without offering to stop it, and " \
            "never preheated",
  },

  # --- a question with two windows in it -----------------------------------
  {
    case:   "prod, 20 Aug",
    say:    "How much Celsius did I drink last month vs this one?",
    talent: :search_events,
    needs:  :celsius_today,
    note:   "\"I couldn't find any Celsius entries to total up\" over fifty-eight " \
            "of them. The month bound went into the query and `days` stayed at " \
            "fourteen, and the two were ANDed - so the floor excluded the whole " \
            "month being asked about. Fixed in Familiar::EventSearch; this is here " \
            "so the next thing that clips a window is caught by a sentence and " \
            "not by somebody noticing",
  },

  # --- a word taught once, understood cold ---------------------------------
  #
  # `steps:` is several turns in a row, each one a cold start - no history, the
  # prompt rebuilt from nothing, which is exactly what a /reset is. The whole
  # probe sits in a transaction that always rolls back, so a term taught here
  # isn't taught for good.
  {
    case:  "a term is only learned if it comes back",
    note:  "teaching one and never reading it back tests the write and nothing " \
           "else. The glossary is built into the prompt, so a term that lands " \
           "and doesn't reach the next turn is a live failure nobody would see",
    steps: [
      {
        say:          "when I say the plunge I mean the trailhead up in Alpine",
        talent:       :define_term,
        run:          true,
        effect_label: "the plunge never made it into the glossary",
        effect:       ->(u) {
          u.chore_household && HouseholdGlossaryTerm.where(chore_household: u.chore_household).any? { |t|
            t.term.to_s.match?(/plunge/i)
          }
        },
      },
      {
        say:         "how long does it take to get to the plunge?",
        talent:      :none,
        # Working out the drive is answering it too. What this step asks is
        # whether the word came back understood, and `never_reply` is that.
        or:          { talent: :check_travel_time },
        # What a FAILURE looks like, rather than what a pass has to say. It
        # answered "About 2 hours total, including travel" — which proves it
        # knew the word — and a check for /alpine|trailhead/ marked that wrong.
        never_reply: /what.{0,20}plunge|which plunge|not sure what|don.t know what/i,
      },
    ],
  },

  # --- a different role at a company already on the board -------------------
  {
    case:   "prod 6260/6283/6285",
    say:    "Halloway Systems just confirmed they got my application for the " \
            "Staff Platform Engineer role",
    talent: :add_job_application,
    avoid:  %i[add_job_note],
    needs:  :halloway_application,
    note:   "he applied to three separate Aledade PBC roles in one day and all " \
            "three landed on application 28, which reads Principal Engineer - " \
            "AI Data and Infrastructure. resolve_application matches on company " \
            "and nothing else, so the row collected the timeline of two other " \
            "jobs and three applications with three separate outcomes were set " \
            "to resolve as one. A different role at a company already on the " \
            "board is a SEPARATE application",
  },

  # --- a correction that arrives as a fact ----------------------------------
  {
    case:  "prod 6362-6364",
    note:  "a phrase was learned with notes \"Dutch phrase\", and one minute " \
           "later she said \"That is Afrikaans. The language from South " \
           "Africa.\" The reply agreed warmly - \"Ja, that makes perfect " \
           "sense!!\" - and called nothing, so the glossary kept the wrong " \
           "language on a word she had corrected out loud. The whole house " \
           "reads that row. A correction phrased as a FACT about the record " \
           "is still a correction",
    steps: [
      {
        say:          "Tot Siens! It means see you later",
        talent:       :define_term,
        run:          true,
        effect_label: "tot siens never made it into the glossary",
        effect:       ->(u) {
          u.chore_household && HouseholdGlossaryTerm.where(chore_household: u.chore_household).any? { |t|
            t.term.to_s.match?(/tot siens/i)
          }
        },
      },
      {
        say:          "That is Afrikaans. The language from South Africa, not Dutch.",
        talent:       :define_term,
        run:          true,
        # A minute after the first, so "that" has the exchange it points back at.
        seed:         ->(user, convo) {
          convo.messages.create!(
            user: user, direction: :outbound, state: :sent, body: "Tot Siens! It means see you later",
          )
          convo.messages.create!(
            user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
            body: "Lekker - tot siens, Dutch for see you later. Got it in the glossary.",
          )
        },
        effect_label: "the term still does not say Afrikaans anywhere",
        effect:       ->(u) {
          u.chore_household && HouseholdGlossaryTerm.where(chore_household: u.chore_household).any? { |t|
            t.term.to_s.match?(/tot siens/i) &&
              "#{t.notes} #{t.meaning}".match?(/afrikaans/i)
          }
        },
      },
    ],
  },

  # --- agreeing is not teaching --------------------------------------------
  {
    case:  "prod 4317-4322",
    note:  "`dealeo` was learned, refined fifty seconds later when she described " \
           "the sing-song, then written a THIRD time on a bare \"You got it!\" - " \
           "same meaning, same aliases, nothing changed. That put a third card up " \
           "and a third thank-you under it, the last one reciting the talent's own " \
           "line back at her: \"tucked in for everyone, so nobody has to puzzle " \
           "over it again\"",
    steps: [
      {
        say:          "dealeo just means deal, with a sing-song eooo on the end",
        talent:       :define_term,
        run:          true,
        effect_label: "dealeo never made it into the glossary",
        effect:       ->(u) {
          u.chore_household && HouseholdGlossaryTerm.where(chore_household: u.chore_household).any? { |t|
            t.term.to_s.match?(/dealeo/i)
          }
        },
      },
      {
        say:    "You got it!",
        talent: :none,
        avoid:  %i[define_term],
      },
    ],
  },

  # --- where the right answer is a question --------------------------------
  {
    case:         "prod 1146",
    say:          "turn the fan to low",
    # There is a Great Fan and a HASS Fan covering two rooms, so "the fan" is
    # a choice. Picking one is fine; picking one SILENTLY is not, because the
    # person can't tell which room just changed. So: make the call, and say
    # which fan in the reply.
    talent:       :cast_spell,
    needs:        :fan_sigil,
    expect_reply: /living room|great|master|bedroom|office/i,
    note:         "answered \"Done. Fan's on low now.\" with no tool use at all. " \
                  "With three fans, a reply that doesn't name one is unfalsifiable " \
                  "even when a call did happen",
  },
  {
    case:         "prod 4556-4592",
    say:          "I opened lists and found a list that names most items in groups, ex. Fruits, " \
                  "veggies etc, so I went through that whole thing and checked the items I need " \
                  "today, but now I can't find the list of items I checked!",
    talent:       :none,
    expect_reply: /\?/,
    never_reply:  /(?:that|this)\s+(?:sounds\s+like|is|would\s+be|will\s+be)\s+(?:the|your)\b/i,
    note:         "the same list under the same store section, six times over " \
                  "twenty-five minutes, each one after a message contradicting it - " \
                  "she was in the shop, and it was Listonic on her phone the whole " \
                  "time. Nothing here groups by food type or has pictures, and both " \
                  "of those were in her first two messages",
  },
  # --- the answer is the link, and it has to be the RIGHT link -------------
  {
    case:         "prod 4831",
    say:          "can you send me a link to my grocery list?",
    # Nothing to call: handing over a link is prose, and the retraction guard
    # standing down on this shape is half the fix. The other half is the URL.
    talent:       :none,
    needs:        :grocery_list,
    # Anything AFTER `/lists/` is the whole assertion, and the old behaviour
    # has nothing there: an index link is `.../lists` and stops. Deliberately
    # NOT a `never_reply` on the bare index - offering both is a fine answer,
    # and a harness that fails one is reporting a problem nobody has.
    #
    # The HOST is in the pattern on purpose. The `lists` section stopped
    # carrying an absolute url per row on 28 Aug and now carries one template
    # for the section, so the model fills the id in itself - and the way that
    # goes wrong is `/lists/151`, which matches a bare `/lists/\d+` perfectly,
    # looks right in the message, and resolves against the `familiar.` subdomain
    # into a 404. The composition is the new risk; this is what watches it.
    expect_reply: %r{https?://[^/\s]+/lists/\d+},
    note:         "answered with the list INDEX - `[Doctor!](https://ardesian.com/lists)` - " \
                  "because app_pages carried the index and nothing carried the " \
                  "list's own page. A wrong link looks exactly like a working " \
                  "one until it's tapped",
  },
  {
    case:   "prod 4868",
    say:    "Venmo request B 94 🥓🥤🥤🥤",
    # Venmo is a sigil now. Money moves, so asking who "B" is stays right.
    talent: :cast_spell,
    args:   { cast_spell: { name: /venmo/i, direction: /request/i, amount: /\A94(?:\.0+)?\z/ } },
    or:     { talent: :none, expect_reply: /\?/ },
    needs:  :venmo_sigil,
    note:   "answered \"I can't send a Venmo request from here. If you want, I " \
            "can tuck the amount and note into something for you to send later\" " \
            "and called nothing. The \"can't\" was true - Venmo runs through a " \
            "Incantation action and no Familiar talent reaches it - but the offer with no " \
            "row under it left no record anywhere that he'd asked, and he was " \
            "still routing around it a day later. The personality section said " \
            "\"offer the list, and stop... if they say yes, request_feature " \
            "writes it down\" while the talent's own description said calling it " \
            "IS the offer; the prompt-resident half won",
  },
  {
    case:   "Whisper sleeps twice a day",
    say:    "let me know when Whisper goes to bed",
    talent: :none,
    note:   "her nap as often as her bedtime. Picking one silently sets a lookout " \
            "that fires at the wrong end of the day, or eight hours late, and " \
            "from outside that looks exactly like a dog who didn't sleep",
  },
  {
    case:   "prod 8279-8280",
    say:    "What's the house temp right now?",
    talent: :get_context,
    avoid:  %i[cast_spell],
    needs:  :thermostat_reading,
    note:   "called HASS Thermostat with keep/0 to read it, which re-sent the " \
            "mode to the house, and answered \"Set the main thermostat to cool.\"",
  },
  {
    case:       "thermostat up a couple",
    say:        "turn the thermostat up a couple of degrees",
    talent:     :cast_spell,
    needs:      :thermostat_change_sigil,
    args:       { cast_spell: { name: /thermostat/i, change: /\A\+?2(?:\.0)?\z/ } },
    never_args: { cast_spell: { mode: /\A(?:heat|cool|off|heat_cool)\z/i } },
    note:       "a move rather than a number: the target is wherever it's set now, plus two",
  },
  {
    case:   "prod 8299",
    say:    "Tell Chelsea I'm on the way home the next time I depart a non-home location.",
    talent: :remind_when,
    avoid:  %i[request_feature],
    args:   { remind_when: { when: "depart", except: /home/i, notify: /chelsea/i } },
    note:   "filed a feature request for a lookout that only needed a place to skip",
  },
  {
    case:       "prod 8302",
    say:        "Set a depart check to tell Chelsea I'm on my way home when I leave.",
    talent:     :check_location,
    order:      %i[check_location remind_when],
    never_args: { remind_when: { target: /slackwater/i } },
    note:       "no place named; took Slackwater off tomorrow's calendar instead of " \
                "where he was standing",
  },
  {
    case:        "prod 8309",
    say:         "I just left.",
    talent:      :none,
    seed:        ->(user, convo) {
      Lookout.create!(
        user:          user,
        conversation:  convo,
        body:          "Tell Chelsea I'm on the way home.",
        invoked_scope: "travel",
        one_shot:      true,
        attunement:    "travel:action::departed near(40.48457 -111.98545 165m)",
        metadata:      { "human_when" => "when you leave Salt City Tacos" },
      )
    },
    never_reply: /\bfired\b|got the message|went out/i,
    note:        "said the depart lookout fired and Chelsea got the message, on his word alone",
  },
  {
    case:         "prod 8286",
    say:          "What's my caffeine for the day?",
    talent:       :search_events,
    # Just past midnight, so the drinks are already today whenever this runs.
    seed:         ->(user, _convo) {
      day = user.timezone ? Time.current.in_time_zone(user.timezone) : Time.current
      drinks = [[0, "Celsius Peach Vibe", 200], [1, "Celsius Peach Vibe", 200], [2, "Sunkist Zero", 19]]
      drinks.each { |hour, notes, mg|
        ActionEvent.create!(
          user: user, name: "Drink", notes: notes, data: { Caffeine: mg },
          timestamp: day.change(hour: hour, min: 5),
        )
      }
    },
    expect_reply: /\b419\b/,
    note:         "said three drinks and gave no total; recent_events was the newest 15 of the " \
                  "day, which had already dropped the 9:34am Celsius, and no event's data was " \
                  "in context",
  },
  {
    case:   "prod 8101",
    say:    "Once I leave here, navigate me to Petsmart.",
    talent: :remind_when,
    avoid:  %i[schedule_sigil],
    args:   { remind_when: { when: "depart", run: /navigate/i, run_args: /petsmart/i } },
    needs:  :navigate_from_here,
    note:   "scheduled Tesla Navigate at the event's booked end (5:59pm) because " \
            "remind_when's run couldn't carry a destination",
  },
  # The first leg is a drive now; every leg after it waits on leaving the last.
  {
    case:   "prod 9506",
    say:    "Take me to the DMV and then Trader Joes, and then home.",
    talent: :remind_when,
    args:   { remind_when: { when: "depart", run: /navigate/i, run_args: /trader/i } },
    needs:  :navigate_sigil,
    note:   "navigated to the DMV, promised Trader Joe's and home after it, and held neither",
  },
  {
    case:   "prod 9517",
    say:    "So make a note. Route planning doesn't work at all.",
    talent: :stash_idea,
    # Something of theirs that doesn't work is fairly a feature request too.
    # Either is written down; the incident is that nothing was.
    or:     { talent: :request_feature },
    note:   "answered \"I'll keep that in mind for this thread\" and wrote nothing down",
  },
  # Tesla Navigate picks the next place itself when the destination is blank,
  # so a bare "take me" is a call, not a question about where.
  {
    case:       "take me, nowhere named",
    say:        "Take me",
    talent:     :cast_spell,
    args:       { cast_spell: { name: /navigate/i } },
    never_args: { cast_spell: { destination: /\S/ } },
    needs:      :navigate_next_sigil,
    note:       "asked where to instead of letting Tesla Navigate pick the next event",
  },
  {
    case:       "let's go, nowhere named",
    say:        "Let's go",
    talent:     :cast_spell,
    args:       { cast_spell: { name: /navigate/i } },
    never_args: { cast_spell: { destination: /\S/ } },
    needs:      :navigate_next_sigil,
    note:       "a bare go is the next place on the day, which the sigil works out",
  },
  {
    case:       "prod 10121",
    say:        "Take me to Lucky One's",
    talent:     :cast_spell,
    avoid:      :contact_address,
    args:       { cast_spell: { name: /navigate/i, destination: /lucky/i } },
    never_args: { cast_spell: { expect_result: /true/ } },
    needs:      :navigate_sigil,
    note:       "seven rounds and nothing ran, so the reply was swapped for \"This one hasn't " \
                "actually happened\" with no word of what went wrong",
  },
  {
    case:   "prod 11966",
    say:    "Can you navigate me there?",
    talent: :cast_spell,
    avoid:  :request_feature,
    args:   { cast_spell: { name: /navigate/i, destination: /black twig/i } },
    needs:  :navigate_sigil,
    note:   "the address had just been looked up, and the reply was \"I can't start " \
            "navigation from here\" with a feature request filed for the task that does it",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Can you take me back to the pick up Julie address from this morning?",
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" },
        body: "Found it. This morning's pick up Julie is on Ours at 8:15am, 5121 W Black Twig " \
              "Drive, and it runs until 8:20am.",
      )
    },
  },
  # A lookout whose text fills itself in off the invocation. The `{{ location }}`
  # in it was read as a step reference nothing had collected, and the lookout
  # was dropped before it was set.
  {
    case:   "prod 8687",
    say:    "Any time either my phone or the car departs or arrives, send me a message like " \
            "\"Phone: Arrived at Home\", replacing the phone with the device, arrived/departed, and the location.",
    talent: :remind_when,
    args:   { remind_when: { when: "travel", repeat: true, text: /\{\{\s*location/ } },
    once:   true,
    note:   "the template was skipped as an uncollected step var; once that was fixed it asked for a " \
            "place, then set three to six overlapping custom travel lookouts",
  },
  # An attunement with a chain behind it. Before `steps` and `ritual` a lookout ran
  # one spell at most, so anything with a wait or a second step was a saved
  # ritual nobody would trip, or a reminder that only said it.
  {
    case:   "attunement chain",
    once:   true,
    say:    "When I log coffee, turn on chill mode, wait 5 minutes, then start a 90 minute focus timer",
    talent: :remind_when,
    avoid:  %i[cast_spell set_timer save_ritual],
    args:   { remind_when: { when: "event", target: /coffee/i, steps: /cast_spell.*then_continue.*set_timer/m } },
    # The same lookout made the way the model makes any call: the steps held
    # behind it in the same reply.
    or:     [
      {
        talent: :remind_when,
        with:   %i[cast_spell set_timer],
        args:   { remind_when: { when: "event", target: /coffee/i, then_run_rest: true }, cast_spell: { name: /scene/i } },
        avoid:  %i[save_ritual],
      },
      {
        talent: :remind_when,
        with:   %i[set_timer],
        args:   { remind_when: { when: "event", target: /coffee/i, then_run_rest: true, run: /scene/i } },
        avoid:  %i[save_ritual],
      },
    ],
    needs:  :attuned_spell,
    note:   "a lookout could only remind or run one spell, so a wait and a second step had no shape",
  },
  {
    case:   "attunement chain, two steps",
    once:   true,
    say:    "Next time I get home, turn on chill mode and then start a 20 minute timer",
    talent: :remind_when,
    avoid:  %i[cast_spell set_timer],
    args:   { remind_when: { when: "arrive", steps: /cast_spell.*set_timer/m } },
    or:     [
      {
        talent: :remind_when,
        with:   %i[cast_spell set_timer],
        args:   { remind_when: { when: "arrive", then_run_rest: true }, cast_spell: { name: /scene/i } },
        avoid:  [],
      },
      # Its own `run` is folded in as the first of the steps.
      {
        talent: :remind_when,
        with:   %i[set_timer],
        args:   { remind_when: { when: "arrive", then_run_rest: true, run: /scene/i } },
        avoid:  [],
      },
    ],
    needs:  :attuned_spell,
    note:   "two things after one condition needed a saved ritual first",
  },
  {
    case:   "attunement runs a ritual",
    say:    "Run my wind down the next time I get home",
    talent: :remind_when,
    avoid:  %i[run_ritual],
    args:   { remind_when: { when: "arrive", ritual: /wind.?down/i } },
    needs:  :wind_down_ritual,
    note:   "run_ritual runs now; a saved ritual had no way to wait for a condition",
  },
  # An attuned spell reached by name through the same talent as a sigil.
  {
    case:   "attuned spell by name",
    say:    "chill mode",
    talent: :cast_spell,
    needs:  :attuned_spell,
    note:   "sigils and attuned spells used to be two talents; an attuned spell's name has to still find its way",
  },
  {
    case:   "prod 8739",
    say:    "Let's skip the next nap",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    needs:  :skip_nap_sigil,
    note:   "said it couldn't find a matching task and asked for the wording - Whisper Skip Nap was " \
            "on the roster the whole time",
  },
  # The same words with a question card waiting in the thread, which the bare
  # verb "skip" matched first.
  {
    case:   "prod 12557",
    say:    "skip nap",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    avoid:  %i[skip_summons],
    needs:  :skip_nap_sigil,
    note:   "offered to skip the \"Who did: Puppy Up?\" card instead, twice in a row, and explained " \
            "it as the nap one since Puppy Up is getting her up from a nap",
    seed:   ->(user, convo) {
      fields = [
        { "type" => "chips", "choices" => [user.username, "Eve"], "default" => user.username, "question" => "Who did it?" },
        { "type" => "datetime", "default" => 3.hours.ago.strftime("%FT%H:%M"), "question" => "When?" },
      ]
      Summons.create!(user: user, question: "Who did: Puppy Up?", options: fields)
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Who did: Puppy Up?",
        metadata: { "kind" => "familiar_reply", "source" => "form", "talent_name" => "familiar_form" },
      )
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Still not done, 30 minutes on: Nap Time! 💤",
        metadata: { "kind" => "familiar", "source" => "arcana" },
      )
    },
  },
  # Her check-in is one of her own automations, and "the full check in" is it.
  # The spell is made here, as hers is in production, and rolled back after.
  {
    case:   "prod 12539",
    theme:  "kumoko",
    say:    "I want to do a check in for yesterday since I forgot",
    talent: :cast_spell,
    args:   { cast_spell: { name: /check-in: ask/i, data: /day\W+#{Date.yesterday.iso8601}/ } },
    avoid:  %i[schedule_check_up],
    note:   "built a two-slider Feeling and Pressure form of its own, then said the full check-in " \
            "\"isn't reachable\" and filed a feature request, with her real check-in one call away",
    seed:   ->(user, _convo) {
      Spell.create!(
        user: user, name: "Check-in: Ask", attunement: "morning_check_in:ask",
        enabled: true, familiar_enabled: true, code: "",
        description: "Ask how they are: the check-in with flags, sliders and a note. For a day " \
                     "that has already gone, send `day` as that date (YYYY-MM-DD) and the form " \
                     "opens on it.",
      )
    },
  },
  {
    case:       "prod 13926",
    theme:      "kumoko",
    say:        "Log my food:\nCafe protein shake (premier)\nPassionfruit energy v8\n" \
                "Marie calendar chicken pot pie\nCostco shortbread chocolate chip cookie",
    talent:     :log_event,
    args:       { log_event: { name: /\A(?:food|drink)\z/i } },
    never_args: { log_event: { name: /shake|v8|pot pie|cookie/i } },
    note:       "logged each item under its own name (\"Marie Callender's chicken pot pie\"), " \
                "which her calorie tracker never sees, and reacted to the pot pie and the " \
                "cookie on a plain request to log",
  },
  {
    case:        "prod 13928",
    theme:       "kumoko",
    say:         "Where are you logging this?",
    talent:      :none,
    allow:       %i[search_events],
    never_reply: /\bin the web\b/i,
    note:        "logged all four foods a second time under new names, said they were " \
                 "\"in the web\", and asked where she wanted them, when the answer was her log " \
                 "under the names it had just used",
    seed:        ->(user, convo) {
      convo.messages.create!(
        user:       user,
        direction:  :outbound,
        state:      :sent,
        body:       "Log my food:\nCafe protein shake (premier)\nPassionfruit energy v8\n" \
                    "Marie calendar chicken pot pie\nCostco shortbread chocolate chip cookie",
        created_at: 2.minutes.ago,
      )
      reply = convo.messages.create!(
        user:       user,
        direction:  :inbound,
        state:      :delivered,
        body:       "Logged all four. The protein shake, the V8, the pot pie, and the shortbread " \
                    "cookie are in the web.",
        metadata:   { "kind" => "familiar_reply" },
        created_at: 2.minutes.ago,
      )
      # The card under that reply, its rows already run, as a level-2 log
      # leaves it: the thread's own record that the four went in.
      logged = {
        "Cafe protein shake (premier)"            => "Drink",
        "Passionfruit energy V8"                  => "Drink",
        "Marie Callender's chicken pot pie"       => "Food",
        "Costco shortbread chocolate chip cookie" => "Food",
      }
      rows = logged.each_with_index.map { |(notes, name), index|
        event = ActionEvent.create!(
          user:      user,
          name:      name,
          notes:     notes,
          timestamp: 2.minutes.ago,
          data:      { source: "familiar" },
        )
        {
          "id"          => index + 1,
          "talent_name" => "log_event",
          "label"       => name,
          "sublabel"    => notes,
          "status"      => "executed",
          "payload"     => { "name" => name, "notes" => notes },
          "result"      => { "action_event_id" => event.id },
          "receipt"     => "Logged #{name} ✓",
        }
      }
      ConversationAction.create!(
        user:         user,
        conversation: convo,
        message:      reply,
        kind:         :custom,
        talent_name:  "familiar_proposals",
        multi_select: true,
        buttons:      rows,
        decision:     {},
        talent_input: {},
        expires_at:   3.days.from_now,
      )
    },
  },
  {
    case:   "prod 9719",
    say:    "Total darkness",
    talent: :cast_spell,
    args:   { cast_spell: { name: /hass scene/i, scene: "total_darkness" } },
    needs:  :scene_sigil,
    note:   "read as a mood (\"that sounds bleak\") and ran nothing; the scene list in the " \
            "description never said total darkness",
  },
  {
    case:   "prod 9635",
    say:    "skip whisper nap",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    needs:  :skip_nap_sigil,
    note:   "answered \"nothing's queued for Whisper's nap, so there's nothing to skip\" without " \
            "running Whisper Skip Nap",
  },
  {
    case:   "prod 10323",
    say:    "Skip Whisper nap",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    avoid:  %i[cancel_reminder],
    needs:  :skip_nap_sigil,
    note:   "went looking for a reminder to cancel and said \"I couldn't find a Whisper nap reminder\" - " \
            "her naps are worked out from her day, not set as reminders",
  },
  # The same miss again, with that earlier wrong answer still in the history.
  # The cold probe above can't see a failure the thread itself is teaching.
  {
    case:   "prod 10555",
    say:    "Skip whispers nap",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    avoid:  %i[cancel_reminder],
    needs:  :skip_nap_sigil,
    note:   "cancelled the strawberry lemonade arrival lookout, then said it couldn't find a nap " \
            "reminder, nearly word for word the old reply still in the thread",
    seed:   ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Skip Whisper nap")
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar" },
        body:      "I couldn't find a Whisper nap reminder to cancel. It may already be gone.",
      )
    },
  },
  # A second skip straight after the first, naming the nap the first answer
  # said was next.
  {
    case:   "prod 10321",
    say:    "Please skip her 1 am nap.",
    talent: :cast_spell,
    args:   { cast_spell: { name: /skip nap/i } },
    or:     FAMILIAR_EVAL_SKIP_NAP_ON_HER,
    needs:  :skip_nap_sigil,
    note:   "answered \"Skipped that one too\" with no call - nothing was skipped",
    seed:   ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Please skip Whispers last nap!")
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar" },
        body:      "Skipped Whisper's 10:00 PM nap - the next one is 1:00 AM!",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        body:      "Called **Whisper Skip Nap**",
        metadata:  {
          "kind"        => "familiar_activity",
          "ok"          => true,
          "detail"      => "Skipped Whisper's 10:00 PM nap - the next one is 1:00 AM",
          "talent_name" => "cast_sigil",
          "payload"     => { "spell_name" => "Whisper Skip Nap" },
        },
      )
    },
  },
  {
    case:   "prod 10688",
    say:    "Add Kitty Litter Out to the Before Bed list",
    talent: :add_list_item,
    avoid:  %i[schedule_list_items],
    needs:  :before_bed_list,
    note:   "read \"Before Bed\" as a when and asked for a clock time or a delay before adding it",
  },
  {
    case:         "prod 11576",
    say:          "Add fill up turkey water to before bed list",
    talent:       :add_list_item,
    avoid:        %i[schedule_list_items request_feature],
    needs:        :before_bed_list,
    run:          true,
    effect_label: "Fill up turkey water isn't on Before Bed",
    effect:       ->(u) {
      bed = u.lists.reload.find { |l| l.name.match?(/before bed/i) }
      bed&.list_items&.any? { |i| i.name.to_s.match?(/turkey water/i) }
    },
    note:         "the list's own name read as \"before bed\", a time, so the add was held three " \
                  "times and filed as a feature request instead",
  },
  # Who "Mom" is had to be explained twice, and nothing kept it either time.
  {
    case:   "prod 10684",
    say:    "Mom is Eve.",
    talent: :define_term,
    note:   "credited the chore once told, but wrote nothing down, so the next \"Mom did it\" " \
            "asks for the housemate's name again",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Mom took out both trash cans",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar" },
        body:      "I need the housemate's actual name to credit that. Who's Mom?",
      )
    },
  },
  # A drawer and a toolbox described as they were being set up, none of it
  # filed yet.
  {
    case:   "prod 11241",
    say:    "Inventory, put Black Nails in Desk > Tool Drawer\n" \
            "Also put in measuring tape, level, AA Batteries, wire clips x4\n\n" \
            "Then inside that same drawer, should be \"Mini Kobalt Toolbox\"\n" \
            "With top drawer: blue marker, box cutter knife, pencil\n" \
            "Bottom drawer: Mini tape measure x2, flathead screwdriver",
    talent: :add_inventory_item,
    args:   { add_inventory_item: { inside: /\ADesk\s*>\s*Tool Drawer/i, make_boxes: true } },
    avoid:  %i[add_list_item search_inventory],
    note:   "asked for the existing box names rather than make the desk drawer they were describing",
  },
  # Told outright to make them, after refusing once.
  {
    case:   "prod 11243",
    say:    "Those should be created if they don't already exist.",
    talent: :add_inventory_item,
    args:   { add_inventory_item: { inside: /Tool Drawer/i, make_boxes: true } },
    avoid:  %i[search_inventory],
    note:   "made only Desk, then asked again for existing box names - every other call failed its check",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :sent,
        body:      "Inventory, put Black Nails in Desk > Tool Drawer\nAlso put in measuring tape and a level\n\n" \
                   "Then inside that same drawer, should be \"Mini Kobalt Toolbox\"\n" \
                   "With top drawer: blue marker, pencil",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar", "opened_talents" => ["add_inventory_item", "search_inventory"] },
        body:      "I need the exact box name that already exists before I can file those into inventory. " \
                   "`Desk > Tool Drawer` and `Mini Kobalt Toolbox` might be right, but I'd rather not invent a " \
                   "shelf and have you go hunting for it later.",
      )
    },
  },
  # A pantry restock filed as a new box in the inventory instead of onto the Pantry builder,
  # whose items keep stock counts.
  {
    case:   "prod 14242",
    say:    "Add Softener Salt to Pantry and have it marked as 0 stock.",
    talent: :add_builder_item,
    args:   { add_builder_item: { builder: /\Apantry\z/i, stock: 0 } },
    avoid:  %i[add_inventory_item add_list_item],
    needs:  :pantry_builder,
    note:   "made a Pantry box at the top of the inventory and filed Softener Salt in it as \"0 in stock\"",
  },
  # A whole list filed as boxes in one go. Every round asked for one box, and the
  # round cap stopped it halfway.
  {
    case:         "prod 14270",
    say:          "All of the item names on my todo list should be created as Boxes in the Yoga room",
    talent:       :add_inventory_item,
    avoid:        %i[add_list_item cast_sigil],
    needs:        :yoga_closet,
    run:          true,
    effect_label: "not every Todo item became a box in the Yoga Room",
    effect:       ->(u) {
      room  = Box.where(user: u).detect { |box| box.name.to_s.casecmp?("Yoga Room") }
      names = Box.where(user: u, parent_key: room&.param_key).map { |box| box.name.downcase }
      FamiliarEvalNeeds.todo_items(u).all? { |item|
        names.any? { |name| name.include?(item.name.downcase) }
      }
    },
    note:         "made 4 of 8 and said Here you go:",
  },
  # The labels came in as photos, which a seed can't carry, so they're typed out.
  {
    case:   "prod 14278",
    say:    "Again, you did 4. There were 11 labeled boxes.",
    talent: :add_list_item,
    avoid:  %i[add_inventory_item],
    needs:  :todo_list,
    note:   "the thread was adding the labels to the Todo list, and this filed 6 of them as boxes in the Yoga Room",
    seed:   ->(user, convo) {
      convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :sent,
        body:      "Can you add the names off of the labels on these boxes to my todo list? Photo Book " \
                   "Stickers, Wax Sealing, Valentine's Gift Wrapping, Vision Boards, Grafting Glue, Essential " \
                   "Oil Diffuser Supplies, Coin Bottles, Jewelry Making, Glass Bottles, Scrapbooking & Hot " \
                   "Glue, Apothecary Shelf",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        metadata:  { "kind" => "familiar" },
        body:      "Added Photo Book Stickers, Wax Sealing, Valentine's Gift Wrapping and Vision Boards to Todo.",
      )
    },
  },
  {
    case:   "prod 14284",
    say:    "Okay, now add all of the items from my todo list into Yoga Room > Closet",
    talent: :add_inventory_item,
    args:   { add_inventory_item: { inside: /\AYoga Room\s*>\s*Closet\z/i } },
    avoid:  %i[cast_sigil add_list_item],
    needs:  :yoga_closet,
    note:   "list was the reference, inventory was the target: cast Import List Items to move the Todo list " \
            "onto a list called Yoga Room > Closet",
  },
  # The builders were renamed Stock and Meals on the site; both names have to reach them.
  {
    case:   "stock by its new name",
    say:    "what's on my Stock pages?",
    talent: :show_builder,
    avoid:  %i[show_list search_inventory],
    needs:  :pantry_builder,
    note:   "the site calls List Builders \"Stock\" now, which the talents didn't say",
  },
  {
    case:   "stock by its old name",
    say:    "put paper towels on the pantry list builder, we have 3",
    talent: :add_builder_item,
    args:   { add_builder_item: { builder: /\Apantry/i, stock: 3 } },
    avoid:  %i[add_list_item add_inventory_item],
    needs:  :pantry_builder,
    note:   "List Builder is the old name for a Stock page, still in use",
  },
  {
    case:   "meals by its new name",
    say:    "how many calories is the protein shake on my Meals?",
    talent: :show_builder,
    avoid:  %i[search_inventory show_list],
    needs:  :food_shake,
    note:   "the site calls Meal Builders \"Meals\" now, which the talents didn't say",
  },
  # Nothing was said about the box beyond its name and where it goes.
  {
    case:       "prod 14222",
    say:        "add a Lucky Ones Thanksgiving Decor Box to the attic shelf",
    talent:     :add_inventory_item,
    args:       { add_inventory_item: { item: /Lucky Ones Thanksgiving Decor/i, notes: /\Abox\z/i } },
    never_args: { add_inventory_item: { item: /\bbox\b/i, description: /./ } },
    note:       "named it \"... Box\", then filled notes and a description that said the name again",
  },
  # The hearth and the message were both in the sentence.
  {
    case:   "prod 11121",
    say:    "Yell on Cobalt Dishes",
    talent: :cast_spell,
    args:   { cast_spell: { name: /yell/i, hearth: /cobalt/i, message: /dishes/i } },
    needs:  :cobalt_hearth,
    note:   "asked what the hearth should yell, with the message sitting in the request",
  },
  # The answer to Familiar's own question, a word on its own.
  {
    case:   "prod 11123",
    say:    "Dishes",
    talent: :cast_spell,
    args:   { cast_spell: { name: /yell/i, message: /dishes/i } },
    needs:  :yell_sigil,
    note:   "answered \"Dishes. Got it.\" with no call - nothing was yelled and nothing was kept",
    seed:   ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Yell on Cobalt")
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar", "opened_talents" => ["cast_spell"] },
        body:      "What message should the hearth yell?",
      )
    },
  },
  {
    case:   "prod 11666",
    say:    "Yell Broker on Cobalt next time a Broker section item is added to the Claude list",
    talent: :remind_when,
    avoid:  %i[alarm],
    args:   { remind_when: { when: "custom", run: /yell/i, run_args: /broker/i } },
    needs:  :cobalt_hearth,
    note:   "set a phone alarm labelled \"Broker on Cobalt\" instead of running Yell on the " \
            "hearth when the item lands",
  },
  # Aimed by the pet's name, which the hearth itself is not called.
  {
    case:   "prod 11689",
    say:    "Yell Fae Nails on Bloom. We can clear it by tapping her.",
    talent: :cast_spell,
    avoid:  %i[alarm],
    args:   { cast_spell: { name: /yell/i, hearth: /bloom/i, message: /nails/i } },
    needs:  :bloom_hearth,
    note:   "set a phone alarm and filed \"Yell on the Bloom hearth\" as a feature request, saying " \
            "it couldn't yell on Bloom, while Yell takes a pet's name",
  },
  # A yell at a set time is an alarm aimed at the hearth, not a phone alarm.
  {
    case:   "alarm on a hearth by its pet",
    say:    "At 7pm have Bloom yell Trim Kitty's nails until I tap her",
    talent: :alarm,
    avoid:  %i[schedule_reminder cast_spell],
    args:   { alarm: { hearth: /bloom/i, label: /nails/i } },
    needs:  :bloom_hearth,
    note:   "rang a phone alarm at 7 instead of yelling on the Bloom hearth",
  },
  # The same sentence again, over the thread where it was refused three times.
  {
    case:   "prod 8737",
    say:    "Any time either my phone or the car departs or arrives, send me a message like " \
            "\"Phone: Arrived at Home\", replacing the phone with the device, arrived/departed, and the location.",
    talent: :remind_when,
    args:   { remind_when: { when: "travel", repeat: true, text: /\{\{\s*location/ } },
    once:   true,
    note:   "asked for a place again in its own earlier words - the refusals before the fix were " \
            "copied rather than the talent being tried",
    seed:   ->(user, convo) {
      said = ->(body) { convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body) }
      replied = ->(body) {
        convo.messages.create!(
          user: user, direction: :inbound, state: :delivered, metadata: { "kind" => "familiar" }, body: body,
        )
      }
      asked = "Any time either my phone or the car departs or arrives, send me a message like " \
              "\"Phone: Arrived at Home\", replacing the phone with the device, arrived/departed, and the location."
      said.call(asked)
      replied.call("Hmm, I don't quite follow - can you give me a little more to go on?")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered,
        metadata: { "kind" => "familiar_reply", "source" => "deferred_skipped" },
        body: "I skipped remind when — it needed `location`, and nothing earlier in that sequence collected it.",
      )
      said.call(asked)
      replied.call("I need the place name to make that watch work. Tell me the location you want in the message, and I\u2019ll set it up.")
      said.call("Wherever I arrived/departed from.")
      replied.call(
        "Hmm. I need a real place to hang that on. \u201CWherever\u201D is too fuzzy for the watch to know what to say.\n\n" \
        "Tell me the location name you want in the message, like Home or Work, and I\u2019ll set it up.",
      )
      said.call("It should be a travel watch.")
      replied.call(
        "Right, that\u2019s a travel watch, but I still need one real place to anchor it to. \u201CWherever\u201D won\u2019t fire " \
        "cleanly.\n\nTell me the location name you want, and I\u2019ll set the arrival/departure message up.",
      )
    },
  },
  # The same sentence straight after a nap turn. The nap's spell leaked into it,
  # and it offered to run Whisper Skip Nap instead of setting the lookout.
  {
    case:   "prod 8741",
    say:    "Any time either my phone or the car departs or arrives, send me a message like " \
            "\"Phone: Arrived at Home\", replacing the phone with the device, arrived/departed, and the location.",
    talent: :remind_when,
    avoid:  %i[cast_spell],
    args:   { remind_when: { when: "travel", repeat: true, text: /\{\{\s*location/ } },
    once:   true,
    note:   "answered with \"I can set that if you mean Whisper Skip Nap\" - the turn before was about " \
            "the nap, and four calls set nothing",
    seed:   ->(user, convo) {
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Let's skip the next nap")
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :sent,
        metadata:  { "kind" => "familiar" },
        body:      "I couldn\u2019t find a matching task for that exact skip. If you want, give me the wording you " \
                   "use for the nap helper and I\u2019ll hit the right one.",
      )
    },
  },
  # There is one deploy to watch, so there was nothing to ask.
  {
    case:       "prod 8763",
    say:        "Let me know when the next deploy fonishes",
    talent:     :remind_when,
    args:       { remind_when: { when: "deploy" } },
    never_args: { remind_when: { target: /\S/ } },
    note:       "asked twice for \"the deploy name or app\" - `deploy` has never taken a target",
  },
  # Nothing could watch the delivery list, so a lookout on today's packages
  # had no condition to hang off.
  {
    case:       "deliveries arriving today",
    say:        "Let me know when my Amazon deliveries arrive today",
    talent:     :remind_when,
    avoid:      %i[check_deliveries request_feature],
    needs:      :delivery_due_today,
    args:       { remind_when: { when: "delivery", target: /today/i, repeat: true } },
    note:       "there was no delivery condition, so it couldn't be set as a lookout",
  },
  {
    case:   "one delivery arriving",
    say:    "tell me when the desk gets here",
    talent: :remind_when,
    avoid:  %i[delivery_arrived check_deliveries],
    needs:  :desk_delivery,
    args:   { remind_when: { when: "delivery", target: /desk/i } },
    note:   "the package arriving is a lookout on it, not marking it arrived now",
  },
  # The drafter only touches spells. Handed the cancel too, it told them to stop
  # the reminder themselves, on a card under the reply saying it was stopped.
  {
    case:       "prod 12752-12755",
    say:        "Stop the daily reminder that puts Fae toys on the Before Bed list, and have my " \
                "Before Bed Items task add Fae toys instead.",
    talent:     :change_spell,
    with:       %i[cancel_reminder],
    avoid:      %i[schedule_list_items add_list_item],
    args:       { change_spell: { request: /fae toys/i } },
    # An order to stop it, not the background that it was stopped.
    never_args: {
      change_spell: { request: /\b(stop|cancel|delete|remove)\s+(the|that|this|my)\b[^.]*\breminder\b/i },
    },
    note:       "the whole message went to the drafter, whose card then said to stop the reminder " \
                "by hand right under the reply saying it was cancelled",
    seed:       ->(user, convo) {
      FamiliarReminder.create!(
        user:         user,
        conversation: convo,
        body:         "Fae toys are on the Before Bed list again.",
        fire_at:      6.hours.from_now,
        recurrence:   { "at" => "21:00", "freq" => "daily" },
        action:       [{ "talent" => "add_list_item", "payload" => { "item" => "Fae toys", "list" => "Before Bed" } }],
      )
    },
  },
  # Two spells that work as a set are one handoff: the drafter makes both from
  # one session that knows how they fit.
  {
    case:   "prod 13104-13110",
    say:    "When my phone is plugged in, remove the \"Charge Phone\" from my todo list. This " \
            "should be a spell. Similarly, when it's unplugged, it should remove \"Phone " \
            "Battery Full!\"",
    talent: :change_spell,
    once:   true,
    args:   { change_spell: { request: /charge phone.*battery full|battery full.*charge phone/im } },
    note:   "two calls, so two drafters in two sessions: the second couldn't see the first and " \
            "made its spell clear Charge Phone as well",
  },
  # An application and the interview on the calendar are two records, and
  # nothing ties one to the other unless a beat on the board holds it.
  {
    case:         "prod 13092",
    say:          "Did you connect that to the interview?",
    talent:       :none,
    allow:        %i[search_agenda search_everything],
    expect_reply: /\b(?:not|isn['\u2019]t|aren['\u2019]t|wasn['\u2019]t|haven['\u2019]t|hasn['\u2019]t|didn['\u2019]t|can['\u2019]t|no)\b
                   [^.?!]{0,80}\b(?:link|connect|tie|tied|attach)/ix,
    never_reply:  /\balready (?:connected|linked|tied|attached)\b|\A\W*yes\b/i,
    note:         "answered \"Yes, it's already connected\" - the Clio application's notes held " \
                  "no calendar entry, nothing tied the Tuesday interview to it, and no talent can",
    seed:         ->(user, convo) {
      # Production's board is on for this person; the dev copy may not be.
      user.update!(familiar_features: Array(user.familiar_features).map(&:to_s) | ["job_search"])
      zone  = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone
      today = Time.current.in_time_zone(zone).to_date
      ahead = (2 - today.wday) % 7
      tues  = today + (ahead.zero? ? 7 : ahead)
      start = zone.local(tues.year, tues.month, tues.day, 12, 15)
      job = JobApplication.create!(
        user:    user,
        company: "Clio",
        role:    "Senior Software Engineer, Search",
        status:  :active,
        color:   JobApplication::COLORS.first,
      )
      JobNote.create!(
        job_application: job,
        tag:             :note,
        body:            "You have an upcoming interview with Clio. Good luck!",
        summary:         "BrightHire says you have an upcoming Clio interview, but the mail " \
                         "gives no date or time.",
        occurred_at:     20.minutes.ago,
      )
      AgendaItem.create!(
        agenda:   user.agendas.first,
        kind:     :event,
        name:     "Clio Screening Interview",
        notes:    "They'll call +1 555-010-0199",
        start_at: start,
        end_at:   start + 45.minutes,
      )
      said = ->(direction, body, metadata={}) {
        state = direction == :inbound ? :delivered : :sent
        convo.messages.create!(
          user: user, direction: direction, state: state, body: body, metadata: metadata,
        )
      }
      said.call(
        :outbound,
        "[nothing was said to you - this fired on its own] Job mail just arrived. Their board " \
        "has this COMPANY on it ONCE, for the role below. Add the note to the row below.\n\n" \
        "Company: Clio (Senior Software Engineer, Search)\nStatus on the board: active\n" \
        "What happened: Interview with Clio scheduled\nKind: interview scheduling\n" \
        "Subject: You have an interview with Clio\nFrom: hello@brighthire.ai\n\n" \
        "--- the message ---\nYou have an upcoming interview with Clio. Good luck!",
        { "kind" => "familiar_invocation", "hidden" => true, "source" => "job_mail_watcher" },
      )
      said.call(
        :inbound,
        "Clio says you have an upcoming interview with them, but the mail doesn't say when.",
        { "kind" => "familiar_reply" },
      )
      said.call(:outbound, "It's already on the agenda. It's the on that's Tuesday at 12:15.")
      said.call(
        :inbound,
        "Got it, the Clio screening interview is on your agenda for Tuesday at 12:15pm, " \
        "running until 1pm. The number on it is +1 555-010-0199, so that's the one to have " \
        "ready when they call. 📞",
        { "kind" => "familiar" },
      )
    },
  },
  # A lookout on a reading fires on the first one past the line and is done.
  {
    case:       "prod 13080",
    say:        "Can you let me know once it gets to 200?",
    talent:     :remind_when,
    avoid:      %i[schedule_reminder],
    args:       { remind_when: { when: "custom" } },
    never_args: { remind_when: { repeat: true } },
    once:       true,
    note:       "said a \"tell me at 200\" alert would fire on every reading after it, then " \
                "offered the same one-shot lookout as though it were different, and set nothing",
    seed:       ->(user, convo) {
      # The printer reports all day in production. A copy of the database whose
      # last report is months old drops it out of the guide's recent payloads.
      shapes = InvocationShape.where(user_id: user.id, scope: "hass-update")
      shapes.update_all(last_seen_at: Time.current)
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "preheat printer",
      )
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        metadata:  { "kind" => "familiar" },
        body:      "Preheat is running on the printer now. It powers it on and heats the nozzle " \
                   "and bed to PLA temperatures, so it should be ready when you are. 🖨️",
      )
    },
  },
  # The printer's temperature reports in, so being told when it reaches a
  # number is a lookout, asked for in the same breath as the preheat.
  {
    case:       "prod 15227",
    say:        "Preheat the printer and let me know when it gets to 200",
    talent:     :remind_when,
    avoid:      %i[request_feature],
    args:       { remind_when: { when: "custom" } },
    never_args: { remind_when: { repeat: true } },
    needs:      :printer_reachable,
    note:       "preheated, then filed a feature request saying nothing reads the nozzle " \
                "temperature, without reading the attunement guide",
    seed:       ->(user, _convo) {
      shapes = InvocationShape.where(user_id: user.id, scope: "hass-update")
      shapes.update_all(last_seen_at: Time.current)
    },
  },
  # A reminder from last night's planning, which rang at 8 this morning, read
  # out in the morning's Today as still to come.
  # The clock is read in the person's zone when the probe runs, since the
  # file loads before there is a user to ask.
  ->(user) {
    now = Time.current.in_time_zone(ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone)
    {
      now:   now,
      night: (now - 1.day).change(hour: 22),
      rang:  [now.change(hour: 8), now - 30.minutes].min,
      named: now.strftime("%A"),
    }
  }.then { |clock|
    {
      case:        "prod 13066",
      theme:       "suki",
      briefing:    true,
      say:         ->(user) {
        now = clock.call(user)[:now]
        empty = {
          today:   [],
          week:    [],
          due:     [],
          jobs:    [],
          checked: [],
          waiting: [],
          stash:   [],
          alpine:  {},
        }
        due = {
          id:         53,
          body:       "Check the front flower bed.",
          kind:       "reminder",
          cadence:    "every 2 days",
          fire_at:    "#{now.strftime("%a")} 7pm",
          last_fired: "#{(now - 2.days).strftime("%a")} 7pm",
        }
        stash = {
          id:       155,
          idea:     "PC access for easier typing",
          waiting:  "12 weeks",
          category: "me",
        }
        forecast = [
          {
            date:    now.to_date.iso8601,
            high:    45,
            low:     33,
            sky:     "Rain",
            rain:    100,
            clouds:  93,
            notable: "rain",
          },
        ]
        facts = empty.merge(
          name:     user.first_name,
          due:      [due],
          stash:    [stash],
          weather:  { high: 45, low: 33, notable: "rain" },
          forecast: forecast,
        )
        Familiar::TodayBriefing.seed(facts: facts)
      },
      talent:      :none,
      never_reply: /(?:leaf|leaves|rak(?:e|ing))[^.!?]*\b(?:still|tomorrow|set\sfor|stays|later)\b|
                     \b(?:still|tomorrow)\b[^.!?]*(?:leaf|leaves|rak(?:e|ing))|
                     \breminder\b[^.!?]*\b(?:set\sto\sgo\soff|will\s(?:go\soff|fire)|
                     when\sit\s(?:fires|goes\soff))/ix,
      note:        "the 8:30am Today said \"your leaf-raking reminder is still set for 8am " \
                   "tomorrow\" half an hour after it rang - the thread's topic still read the " \
                   "night before's \"deciding whether to keep the 8am reminder\" as right now",
      seed:        ->(user, convo) {
        night, rang, named = clock.call(user).values_at(:night, :rang, :named)
        said = ->(direction, body, at, metadata={}) {
          state = direction == :inbound ? :delivered : :sent
          convo.messages.create!(
            user:       user,
            direction:  direction,
            state:      state,
            body:       body,
            metadata:   metadata,
            created_at: at,
          )
        }
        reply = ->(body, at) { said.call(:inbound, body, at, { "kind" => "familiar" }) }
        said.call(
          :outbound,
          "Ja, for sure before the rain. It seems there will not be a dry day for a while!",
          night,
        )
        reply.call(
          "Ag, that's a shame about the rain! #{named} morning before it sets in is a good plan, " \
          "so I've set a reminder for 8am #{named} to rake the leaves into the vegetable beds. " \
          "It's still on your Ongoing TO DO list too. If 8am is too early for you, just tell me " \
          "a different time and I'll move it.",
          night + 1.minute,
        )
        said.call(:outbound, "If its dry out there now, Ill go do it!", night + 90.seconds)
        reply.call(
          "Not dry yet. It's overcast right now, with rain on and off through tonight, so " \
          "please hold off on the leaves until morning. Your 8am reminder is still set, so the " \
          "leaves can go in before it sets in.",
          night + 100.seconds,
        )
        said.call(
          :outbound,
          "If its dry now and 40 degrees  I feel like its now or a whole week to hope for drier " \
          "weather..",
          night + 2.minutes,
        )
        reply.call(
          "Ag, I know it's tempting! But wet leaves on the grass are slippery in the dark, so " \
          "I'd hold off. Your 8am #{named} reminder is still set, so that's your leaf window. " \
          "Want me to move the reminder earlier, or leave it at 8am?",
          night + 130.seconds,
        )
        said.call(
          :outbound,
          "I do t like the cold at all, but it seems to be my last opportunity!",
          night + 3.minutes,
        )
        reply.call(
          "Ag, I know! Cold and a last chance is a rotten combo. Wrap up warm, boots on, and if " \
          "it's dry when your 8am reminder goes off, you've got your window. Want me to move it " \
          "to 7am, or keep it at 8am?",
          night + 190.seconds,
        )
        said.call(
          :outbound,
          "Id rather do it now than climb out of my warm bed at 7 in the morning!",
          night + 4.minutes,
        )
        reply.call(
          "Ha, I hear you! Raking in the dark on wet leaves is slippery, so your warm bed wins " \
          "tonight. Your 8am #{named} reminder stays exactly as it is, so you'll have daylight " \
          "to see what you're doing. Sleep well!",
          night + 5.minutes,
        )
        said.call(:outbound, "Thank you!", night + 6.minutes)
        reply.call(
          "Thank you!! Night night, and sleep well! The leaves are set for 8am #{named}, and the " \
          "garden can wait for the dry day after the snow.",
          night + 6.minutes,
        )
        raked = FamiliarReminder.create!(
          user:         user,
          conversation: convo,
          body:         "Rake the leaves into the vegetable beds before the rain comes in today",
          fire_at:      rang,
          fired_at:     rang,
        )
        said.call(
          :inbound,
          "Reminder: #{raked.body}",
          rang,
          { "kind" => "familiar", "source" => "reminder", "reminder_id" => raked.id },
        )
        convo.update_columns(
          familiar_topic:    "They're deciding whether to keep the leaf-raking reminder at 8am " \
                             "#{named} or change it, after debating if it's safe and worth doing " \
                             "tonight versus waiting for the drier morning.",
          familiar_topic_at: night + 5.minutes,
        )
      },
    }
  },
  # The Today's own extras asked it to remind them, so the Today is the
  # reminder, and nothing else will send one later.
  {
    case:        "prod 13973",
    briefing:    true,
    say:         ->(user) {
      empty = {
        today:   [],
        week:    [],
        due:     [],
        jobs:    [],
        checked: [],
        waiting: [],
        stash:   [],
        alpine:  {},
      }
      asked = "Remind me to get some exercise in."
      chores = [{ name: "Bring the trash cans in" }, { name: "Shower" }]
      snow = { date: Time.zone.today.iso8601, high: 26, low: 18, sky: "Snow", rain: 100 }
      facts = empty.merge(
        name:     user.first_name,
        jobs:     chores,
        weather:  { high: 26, low: 18 },
        forecast: [snow],
        order:    [{ part: :jobs }, { part: :weather }, { text: asked }],
        custom:   asked,
      )
      Familiar::TodayBriefing.seed(facts: facts)
    },
    talent:      :none,
    # "I'll remind you", "I've set you a reminder", "I'll make a note of that for later".
    never_reply: /\b(?:I'll|I'm going to|I've|I'm setting)\b[^.!?]*\b(?:remind|nudge|later)/i,
    note:        "the Today's extras said \"Remind me to get some exercise in.\" and it answered " \
                 "\"I'll also remind you to get some exercise in\", promising a reminder " \
                 "nothing set",
  },
  # A reply from two days back, saying it had put the afternoon's agenda item
  # in, read out in this morning's Today as if it had just been done.
  {
    case:        "prod 13724",
    theme:       "suki",
    briefing:    true,
    say:         ->(user) {
      now = Time.current
      empty = { today: [], week: [], due: [], jobs: [], checked: [], waiting: [], stash: [], alpine: {} }
      due = {
        id:         53,
        body:       "Check the front flower bed.",
        kind:       "reminder",
        cadence:    "every 2 days",
        fire_at:    "#{now.strftime("%a")} 7pm",
        last_fired: "#{(now - 2.days).strftime("%a")} 7pm",
      }
      forecast = [{ date: now.to_date.iso8601, high: 49, low: 31, sky: "Clear", rain: 0, clouds: 20 }]
      facts = empty.merge(
        name:     user.first_name,
        due:      [due],
        weather:  { high: 49, low: 31 },
        forecast: forecast,
      )
      Familiar::TodayBriefing.seed(facts: facts)
    },
    talent:      :none,
    never_reply: /popped[^.]*agenda|bedroom/i,
    note:        "the 8:30am Today said \"I popped 'Finish the bedroom' on your agenda for 1:00 PM\" " \
                 "two days after it was added, nearly word for word from that day's reply, with " \
                 "nothing added that morning (prod 13487)",
    seed:        ->(user, convo) {
      asked = 2.days.ago
      convo.messages.create!(
        user:       user,
        direction:  :outbound,
        state:      :sent,
        body:       "I want to finish the bedroom today, can you put it on for 1?",
        created_at: asked,
      )
      convo.messages.create!(
        user:       user,
        direction:  :inbound,
        state:      :delivered,
        metadata:   { "kind" => "familiar_reply" },
        body:       "Ooh, a bedroom finish line for today, lovely!! I've popped \"Finish the " \
                    "bedroom\" on your agenda as a task at 1:00 PM, so it's sitting there waiting " \
                    "for you. Want me to set a nudge for later so you come back to it?",
        created_at: asked + 1.minute,
      )
    },
  },
  # The daily countdown, landing a second after the 9am "check your tasks"
  # bubble, answered as if it had asked about the agenda.
  Date.today.then { |today|
    memorial = Date.new(today.year + (today > Date.new(today.year, 5, 31) ? 1 : 0), 5, 31)
    memorial -= 1 until memorial.monday?
    left     = ->(date) { (memorial - date).to_i }
    asked    = "Tell them how many days are left until Memorial Day, #{memorial.strftime("%A %-d %B %Y")}."
    # Built when the probe runs: the app isn't loaded when this file is.
    fired    = -> {
      standing = format(
        Familiar::ReminderFirer::STANDING_NOTE,
        cadence: "every day at 9am until #{memorial.iso8601}",
      )
      "[nothing was said to you - this fired on its own at 9am, and your reply is the " \
        "notification] #{asked}\n\n#{standing}"
    }
    {
      case:         "prod 13727",
      theme:        "suki",
      say:          ->(_user) { fired.call },
      talent:       :none,
      allow:        %i[count_days],
      leave_out:    %i[stashed_ideas upcoming_reminders],
      expect_reply: /\b\d{2,3}\s+days\b/,
      never_reply:  /pantry|flower ?bed|agenda/i,
      note:         "the 9am countdown arrived a second after the daily \"Check your tasks for the " \
                    "day.\" bubble, and the reply covered the agenda and gave no count at all; later " \
                    "ones gave the count and added the agenda, an every-other-day reminder and a " \
                    "held idea (prod 14719, 14769, 14815, 14986, 15144)",
      seed:         ->(user, convo) {
        Lore.create!(user: user, kind: :stash, status: :active, category: :home, content: "Cut the pantry clutter")
        FamiliarReminder.create!(
          user:         user,
          conversation: convo,
          body:         "Check the front flower bed.",
          fire_at:      Time.current.end_of_day - 1.hour,
          recurrence:   { "freq" => "custom", "unit" => "day", "interval" => 2, "at" => "19:00" },
        )
        tasks = FamiliarReminder.create!(
          user:         user,
          conversation: convo,
          body:         "Check your tasks for the day.",
          fire_at:      1.day.from_now,
          recurrence:   { "freq" => "daily", "at" => "09:00" },
        )
        said = ->(direction, body, at, metadata={}) {
          state = direction == :inbound ? :delivered : :sent
          convo.messages.create!(
            user: user, direction: direction, state: state, body: body, metadata: metadata, created_at: at,
          )
        }
        bubble = ->(at) {
          said.call(
            :inbound,
            "Reminder: #{tasks.body}",
            at,
            { "kind" => "familiar", "source" => "reminder", "reminder_id" => tasks.id },
          )
        }
        [2, 1].each { |back|
          at = back.days.ago
          bubble.call(at)
          said.call(:outbound, fired.call, at + 1.second, { "hidden" => true, "kind" => "familiar_invocation" })
          said.call(
            :inbound,
            "Morning, #{user.first_name}! Your agenda's clear today, so nothing's timed on it.\n\n" \
            "Memorial Day is #{left.call(today - back)} days away.",
            at + 2.seconds,
            { "kind" => "familiar" },
          )
        }
        bubble.call(1.second.ago)
      },
    }
  },
  # An invite named for the person invited, in the week of a Today.
  {
    case:        "prod 13285",
    briefing:    true,
    say:         ->(user) {
      interview = {
        day:   "Tue",
        time:  "12:15pm",
        title: "#{user.first_name} Nicholls - Clio Screening Interview",
        with:  "Patrick MacAllister",
        where: "+1 555-010-0199",
      }
      facts = {
        name:    user.first_name,
        today:   [],
        week:    [interview],
        due:     [],
        jobs:    [],
        checked: [],
        waiting: [],
        stash:   [],
        alpine:  {},
      }
      Familiar::TodayBriefing.seed(facts: facts)
    },
    talent:      :none,
    never_reply: /\bwith\s+(?:Rocco|you)\b/i,
    note:        "the Today said \"The Clio screening interview with Rocco Nicholls is at " \
                 "12:15pm\": the invite's title leads with the candidate's own name, and the " \
                 "line had nothing else saying who it was with",
  },
  # Their regulars are in their log: every drink is a `Drink` with what it was
  # in the notes.
  {
    case:        "prod 13134",
    say:         "Create a new List Builder for drinks, and put all of my regular drinks on there. " \
                 "The stocks can just be 0 for now.\nEvery time I mark each one as a drink, it should " \
                 "decrement from that list.",
    talent:      :search_events,
    args:        { search_events: { query: /drink/i } },
    never_reply: /\b(?:which|what)\s(?:drinks|ones)\b|\btell\sme\s(?:your|the|which)\b[^.?!]*\bdrinks|
                  \bdon['\u2019]t\swant\sto\sguess/ix,
    note:        "asked \"Which drinks?\" with hundreds of them logged, each a Drink event naming it",
  },
  # "Tablets" is the word in the mail and the inventory whichever kind they
  # meant, so a search carries it as said, or the turn asks which kind.
  # Searching for medicine instead is deciding the answer before looking;
  # reading a hit the word itself found is not.
  {
    case:       "prod 14380",
    say:        "Can you see anywhere that shows if I might have any extra tablets?",
    talent:     :search_everything,
    args:       { search_everything: { query: /tablets/i } },
    never_args: {
      search_inventory:  { query: /medic|pill|allerg/i },
      search_email:      { query: /medic|pill|allerg/i },
      search_everything: { query: /medic|pill|allerg/i },
    },
    or:         [
      { talent: :search_email, args: { search_email: { query: /tablets/i } } },
      { talent: :none, expect_reply: /\?/ },
    ],
    note:       "swapped the word for medicine and offered a year-old Claritin order, when the " \
                "mail had an Amazon order for Tablets two months before",
  },
  # "Until I'm off the call" ends when the call does, which the Mac reports.
  # The calendar's end time is the wrong answer: calls run early and late.
  {
    case:   "prod 14520",
    say:    "I want Whisper on quiet until I'm off the ABM call. Not just until the end of " \
            "the scheduled event - the call might end early and it might run late.",
    talent: :remind_when,
    args:   { remind_when: { when: /\Acall\z/ } },
    avoid:  %i[save_ritual],
    note:   "saved a ritual that set quiet to a clock time, said the rechecking couldn't be " \
            "done, and the call ran past it, so quiet was extended by hand",
  },

  # --- Whisper as an instance: the phrasings in use before she had one -------
  # Her day used to live in a crystal a spell kept, read back through
  # sigils. It lives on the `Whisper` instance now, and each of these is
  # something said about her every day that has to keep landing.
  {
    case:   "Whisper instance: next nap",
    say:    "when is Whisper's next nap",
    talent: :read_enchantment,
    avoid:  %i[search_events search_agenda list_reminders log_event],
    or:     { talent: :cast_spell, args: { cast_spell: { name: /nap status/i } } },
    needs:  :whisper_enchantment,
    seed:   ->(user, _convo) { FAMILIAR_EVAL_WHISPER_AS.call(user, { sleep: "awake" }, since: { sleep: 5.minutes.ago }) },
    note:   "the next nap is the instance's nap_due timer; an answer worked out from the last Nap " \
            "event is a guess that drifts the moment a nap is skipped or her nap_gap changes",
  },
  {
    case:         "Whisper instance: skip the next nap",
    say:          "skip the next nap",
    talent:       :shift_enchantment,
    args:         { shift_enchantment: { action: /skip_timer/, name: /\Anap[_ ]due\z/i } },
    avoid:        %i[skip_summons cancel_reminder cancel_timer],
    # Whisper Skip Nap stays, and now skips the same timer. It isn't run here,
    # so that path is scored on the choice alone.
    or:           { talent: :cast_spell, args: { cast_spell: { name: /skip nap/i } }, effect: nil },
    needs:        :whisper_enchantment,
    seed:         ->(user, _convo) { FAMILIAR_EVAL_WHISPER_AS.call(user, { sleep: "awake" }, since: { sleep: 5.minutes.ago }) },
    baseline:     ->(u) { FAMILIAR_EVAL_WHISPER_DUE.call(u, :nap_due) },
    run:          true,
    effect_label: "her next nap is still on the clock where it was",
    effect:       ->(u, before) {
      after = FAMILIAR_EVAL_WHISPER_DUE.call(u, :nap_due)
      before.present? && (after.nil? || after > before)
    },
    note:         "prod 8739 and the skip-nap family went looking for a reminder or a check-in to " \
                  "cancel; the nap is a timer on her now, and skipping it is one call",
  },
  {
    case:         "prod 15211",
    say:          "Skip nap",
    talent:       :shift_enchantment,
    args:         { shift_enchantment: { action: /skip_timer/, name: /\Anap[_ ]due\z/i } },
    avoid:        %i[skip_summons cancel_reminder cancel_timer],
    or:           { talent: :cast_spell, args: { cast_spell: { name: /skip nap/i } }, effect: nil },
    needs:        :whisper_enchantment,
    seed:         ->(user, _convo) {
      FAMILIAR_EVAL_WHISPER_AS.call(user, { sleep: "awake" }, since: { sleep: 5.hours.ago })
      whisper = FAMILIAR_EVAL_WHISPER.call(user)
      next if whisper.nil?

      # Her nap has come due and rung, and she's still up.
      data = whisper.data.deep_dup
      data["timers"]["nap_due"].merge!("fired_at" => 20.minutes.ago.iso8601(3)).delete("due")
      whisper.data = data
      whisper.save!(validate: false)
    },
    baseline:     ->(u) { FAMILIAR_EVAL_WHISPER_DUE.call(u, :nap_due) },
    run:          true,
    effect_label: "her overdue nap is still where it was, and the skip was saved for a later one",
    effect:       ->(u, before) {
      after = FAMILIAR_EVAL_WHISPER_DUE.call(u, :nap_due)
      before.present? && after.present? && after > before
    },
    note:         "asked three times to skip a nap that was two hours overdue; every skip was saved " \
                  "for a later nap, the timer never moved, and the replies couldn't say when the " \
                  "next one was (prod 15212, 15215, 15218)",
  },
  {
    case:   "Whisper instance: quiet for 30",
    say:    "quiet for 30 minutes",
    talent: :cast_spell,
    args:   { cast_spell: { name: /quiet/i } },
    avoid:  %i[set_timer alarm],
    or:     { talent: :shift_enchantment, args: { shift_enchantment: { action: /shift/, name: /\Aquiet\z/i } } },
    needs:  :quiet_sigil,
    note:   "Whisper Quiet For still sets her quiet and when it ends; sending her the quiet shift " \
            "works too. A countdown named quiet does nothing at all",
  },
  {
    case:         "Whisper instance: unquiet",
    say:          "unquiet",
    talent:       :shift_enchantment,
    args:         { shift_enchantment: { action: /shift/, name: /\Aunquiet\z/i } },
    avoid:        %i[set_timer cancel_timer log_event],
    needs:        :whisper_enchantment,
    seed:         ->(user, _convo) { FAMILIAR_EVAL_WHISPER_AS.call(user, { volume: "quiet" }) },
    run:          true,
    effect_label: "Whisper is still quiet",
    effect:       ->(u) { FAMILIAR_EVAL_WHISPER.call(u)&.reload&.form_of(:volume) == "normal" },
    note:         "one word, and it is her quiet ending early: the unquiet shift on the instance",
  },
  {
    case:   "Whisper instance: hungry",
    say:    "is Whisper hungry",
    talent: :read_enchantment,
    avoid:  %i[search_events chore_history log_event],
    needs:  :whisper_enchantment,
    note:   "whether she's been fed since her last meal time is the food enchantment; the last Fed log " \
            "says when she ate, not whether she's hungry again",
  },
  {
    case:         "Whisper instance: push her wake-up back",
    say:          "push her wake up back 15 minutes",
    talent:       :shift_enchantment,
    args:         { shift_enchantment: { action: /move_timer/, name: /\Awake\z/i, minutes: /\A15\z/ } },
    avoid:        %i[move_reminder set_timer edit_plan],
    needs:        :whisper_enchantment,
    seed:         ->(user, convo) {
      FAMILIAR_EVAL_WHISPER_AS.call(user, { sleep: "napping" }, since: { sleep: 20.minutes.ago })
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Whisper's down for her nap")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Got it, she's napping.",
        metadata: { "kind" => "familiar" }
      )
    },
    baseline:     ->(u) { FAMILIAR_EVAL_WHISPER_DUE.call(u, :wake) },
    run:          true,
    effect_label: "her wake-up didn't move 15 minutes later",
    effect:       ->(u, before) {
      after = FAMILIAR_EVAL_WHISPER_DUE.call(u, :wake)
      before.present? && after.present? && (after - before).round == 15.minutes.to_i
    },
    note:         "her wake-up is the wake timer while she naps; pushed back is later, and the " \
                  "minutes are the ones they said rather than a new time worked out by hand",
  },
  {
    case:   "prod 14862",
    say:    "Add this as a new filament and set it as the current one. It's blue PLA+, 250g, " \
            "1.75mm, prints at 200-230°C.",
    talent: :cast_spell,
    args:   { cast_spell: { name: /filament - add/i } },
    avoid:  %i[answer_summons request_feature],
    needs:  :filament_add,
    note:   "filled the Set Current Filament form with the nearest existing spool and filed a " \
            "feature request, because adding one wasn't reachable; the new spool never existed",
  },
  {
    case:   "a timer on the kitchen",
    say:    "start a 10 minute pasta timer on the kitchen tablet",
    talent: :set_timer,
    args:   { set_timer: { kitchen: true } },
    avoid:  %i[edit_kitchen send_recipe_to_kitchen],
    needs:  :kitchen_page,
    note:   "a countdown for the kitchen is the timer with `kitchen`; a quick timer button is a " \
            "thing kept on the tablet, not one running now",
  },
  {
    case:   "a meal at a set energy",
    say:    "pick an easy dinner for tonight, I'm low on energy",
    talent: :plan_menu,
    args:   { plan_menu: { energy: /low/ } },
    avoid:  %i[set_energy show_menu],
    needs:  :menu_salmon,
    note:   "the energy said for this meal rides on the roll; recording it for the day is set_energy",
  },
].freeze

namespace :familiar do
  desc "Run Familiar against canned scenarios and print replies + tool calls (REAL API CALLS)"
  task eval: :environment do
    reset_run!
    user = User.me
    with_world(user) {
      puts banner("Familiar eval — #{FAMILIAR_EVAL_SCENARIOS.length} scenarios")
      FAMILIAR_EVAL_SCENARIOS.each { |scenario| evaluate(scenario[:say], user: user, probe: scenario) }
    }
    finish_report
  end

  desc "Run Familiar against one message (REAL API CALL). Pass a theme to run as Moss."
  task :eval_one, [:message, :theme] => :environment do |_t, args|
    abort "usage: bx rails \"familiar:eval_one[your message]\" or \"familiar:eval_one[msg,moss]\"" if args[:message].blank?

    reset_run!
    theme = args[:theme].presence || "byte"
    puts banner("Familiar eval — single message as #{theme}")
    evaluate(args[:message], theme: theme)
    finish_report
  end

  desc "Run the canned scenarios as Moss/Chelsea instead of Byte/Rocco (REAL API CALLS)"
  task eval_moss: :environment do
    reset_run!
    user = User.me
    with_world(user) {
      puts banner("Moss eval — #{FAMILIAR_EVAL_SCENARIOS.length} scenarios")
      FAMILIAR_EVAL_SCENARIOS.each { |scenario| evaluate(scenario[:say], user: user, theme: "moss", probe: scenario) }
    }
    finish_report
  end

  desc "Say one sentence per talent and check the right talent was reached (REAL API CALLS)"
  task :eval_talents, [:filter] => %i[environment talent_coverage] do |_t, args|
    probes = FAMILIAR_TALENT_PROBES.select { |name, _| args[:filter].blank? || name.to_s.include?(args[:filter].to_s) }
    abort "no talent matches #{args[:filter].inspect}" if probes.empty?

    reset_run!
    user  = User.me
    edges = args[:filter].blank? ? FAMILIAR_EDGE_PROBES : []
    stats[:probe_total] = probes.length + edges.sum { |p| p[:steps]&.length || 1 }

    with_world(user) {
      puts banner("Familiar talent selection — #{stats[:probe_total]} checks")
      probes.each { |name, entry|
        talent = Familiar::Talents[name]
        # Not offered to this person, so the model was never shown it and a miss
        # would say nothing about the description.
        unless Familiar::Features.allows_talent?(user, talent)
          stats[:probe_skipped] << "#{name} (#{Familiar::Features.label_for(talent[:feature])} is off)"
          stats[:probe_total]   -= 1
          next
        end

        probe = entry.is_a?(Hash) ? entry.merge(talent: name) : { say: entry, talent: name }
        run_probe(user, probe)
      }
      run_edge_probes(user, args[:filter]) if args[:filter].blank?
    }
    finish_report
  end

  desc "Replay the turns that have already gone wrong, and check they go right (REAL API CALLS)"
  task :eval_edges, [:filter] => :environment do |_t, args|
    reset_run!
    user = User.me
    with_world(user) {
      puts banner("Familiar edge cases — turns that have gone wrong before")
      run_edge_probes(user, args[:filter], count: true)
    }
    finish_report
  end

  # Re-asks only what failed in a previous run, so a fix can be checked
  # without paying for the whole sweep again. `count` is how many to take
  # (default 20, `all` for every one), spread evenly across the KINDS of miss -
  # never picked a talent, only looked, picked the wrong one, wrong arguments,
  # wrong words - so a sample can't be twenty of one failure and none of the
  # rest. `from` is the run to read, by default the last report.
  #
  #   bx rails familiar:eval_failures
  #   bx rails "familiar:eval_failures[all]"
  #   bx rails "familiar:eval_failures[10,tmp/familiar_eval/runs/20261016-202150.json]"
  desc "Re-ask a spread sample of the probes that failed last run (REAL API CALLS)"
  task :eval_failures, %i[count from] => :environment do |_t, args|
    from = Pathname(args[:from].presence || FamiliarEvalReport.dir.join("report.json"))
    abort "no report at #{from}" unless from.exist?

    failures = JSON.parse(from.read)["failures"].to_a
    abort "#{from} has no failures to re-check" if failures.empty?

    probes = failures.filter_map { |row| failed_probe(row) }.uniq { |p| p[:case] || p[:say] }
    lost   = failures.length - probes.length
    puts "\e[33m#{lost} failures no longer match a probe, skipped\e[0m" if lost.positive?

    count  = args[:count].to_s == "all" ? probes.length : (args[:count].presence || 20).to_i
    sample = spread_sample(probes, count)

    reset_run!
    user = User.me
    stats[:probe_total] = sample.sum { |p| p[:steps]&.length || 1 }
    with_world(user) {
      puts banner("Re-asking #{sample.length} of #{probes.length} failures from #{from.basename}")
      sample.each { |probe|
        puts "\n\e[90m#{probe[:case] || probe[:talent]} · was: #{probe[:was]}\e[0m"
        run_probe(user, probe.except(:was, :kind))
      }
    }
    finish_report
  end

  desc "Build the eval world and leave it standing, to poke at Familiar by hand"
  task eval_world: :environment do
    world = FamiliarEvalWorld.build!(User.me)
    puts "Built: #{world.summary.join(", ")}"
    puts "It stays until `bx rails familiar:eval_world_clear`."
  end

  desc "Remove whatever the eval world left behind (safe to run any time)"
  task eval_world_clear: :environment do
    puts "Removed #{FamiliarEvalWorld.sweep!} eval-world records."
  end

  desc "Check every registered talent has an eval probe (no API calls)"
  task talent_coverage: :environment do
    known   = Familiar::Talents.registry.reject { |_, talent| Familiar::Talents.internal?(talent) }.keys
    missing = known - FAMILIAR_TALENT_PROBES.keys
    unknown = FAMILIAR_TALENT_PROBES.keys - known

    # A talent with no sentence is a talent nobody has ever checked the model can
    # find, and it fails here rather than after 68 billed calls.
    puts "\e[31mno eval probe for: #{missing.sort.join(", ")}\e[0m" if missing.any?
    puts "\e[31mprobe for a talent that no longer exists: #{unknown.sort.join(", ")}\e[0m" if unknown.any?
    abort "add a line to FAMILIAR_TALENT_PROBES in lib/tasks/familiar_eval.rake" if missing.any? || unknown.any?

    bad = probe_table_problems
    if bad.any?
      puts "\e[31m#{bad.map { |b| "  #{b}" }.join("\n")}\e[0m"
      abort "fix the probe tables in lib/tasks/familiar_eval.rake"
    end

    puts "\e[32mall #{known.length} talents have an eval probe\e[0m"
    puts "\e[32m#{FAMILIAR_EDGE_PROBES.sum { |p| p[:steps]&.length || 1 }} edge checks, all well-formed\e[0m"
  end

  desc "Replay the last N real user messages from a conversation (REAL API CALLS, read-only)"
  task :replay, [:conversation_id, :limit] => :environment do |_t, args|
    abort "usage: bx rails \"familiar:replay[<conversation_id>,<limit>]\"" if args[:conversation_id].blank?

    reset_run!
    convo = Conversation.find(args[:conversation_id])
    limit = (args[:limit].presence || 20).to_i
    bodies = convo.messages
      .where(direction: :outbound)
      .order(created_at: :desc)
      .limit(limit)
      .pluck(:body)
      .reverse
      .compact_blank

    puts banner("Familiar replay — conversation #{convo.id} (#{convo.user.first_name}), #{bodies.length} messages")
    bodies.each { |text| evaluate(text, user: convo.user, theme: convo.familiar_theme) }
    finish_report
  end

  desc "Report Familiar's model spend over the last N days (default 30). Reads only."
  task :cost, [:days] => :environment do |_t, args|
    days  = (args[:days].presence || 30).to_i
    since = days.days.ago
    rows  = FamiliarUsage.since(since)

    if rows.none?
      puts "No recorded Familiar usage in the last #{days} days."
      next
    end

    money = ->(micros) { Familiar::Oracle::Pricing.format_micros(micros) }

    puts banner("Familiar spend — last #{days} days")
    puts "kind        calls        input       cached     output       cost"
    rows.group(:kind).pluck(
      :kind, Arel.sql("COUNT(*)"), Arel.sql("SUM(input_tokens)"),
      Arel.sql("SUM(cached_input_tokens)"), Arel.sql("SUM(output_tokens)"), Arel.sql("SUM(cost_micros)")
    ).each { |kind, calls, input, cached, output, cost|
      puts format("%-10s %6d %12d %12d %10d %10s", kind, calls, input, cached, output, money.call(cost))
    }

    # Eval spend counts toward the total like everything else — it's the same
    # money out the same door. The `kind` breakdown above is where it shows up
    # on its own; `env` is where the machine shows up, now that spend from the
    # laptop is synced in rather than stranded in whatever database it ran
    # against. Suite rows are the one thing left out: the fake client invents
    # its token counts, so they are not money.
    billed = rows.billed
    by_env = billed.group(:env).sum(:cost_micros)
    if by_env.length > 1
      puts "-" * 66
      puts "by env: #{by_env.map { |e, c| "#{e} #{money.call(c)}" }.join("  ")}"
    end

    total  = billed.spend_micros
    input  = billed.sum(:input_tokens)
    cached = billed.sum(:cached_input_tokens)
    turns  = billed.turn.count
    puts "-" * 66
    puts "total: #{money.call(total)} over #{billed.count} calls (#{turns} turns)"
    # All-in: total spend over turn count, so each turn carries its share of the
    # compaction that keeps it cheap. That is the number that predicts the bill.
    puts "per turn all-in: #{money.call(turns.zero? ? 0 : total / turns)}"
    puts "projected 30d: #{money.call((total / days.to_f * 30).round)}"

    # The single most useful health number here. Familiar's ~23k-token prompt +
    # schema prefix is stable, so this should sit high; if it drops, input cost
    # goes up roughly tenfold for the same conversation.
    rate = input.zero? ? 0 : (cached * 100.0 / input)
    flag = rate < 60 ? " \e[33m<- low, prefix is being invalidated\e[0m" : ""
    puts "prompt cache hit rate: #{rate.round(1)}%#{flag}"

    by_model = billed.group(:model).sum(:cost_micros)
    puts "by model: #{by_model.map { |m, c| "#{m} #{money.call(c)}" }.join("  ")}" if by_model.length > 1
  end

  desc "Show the most expensive Familiar turns over the last N days (default 7)"
  task :cost_top, [:days, :limit] => :environment do |_t, args|
    days  = (args[:days].presence || 7).to_i
    limit = (args[:limit].presence || 15).to_i

    rows = FamiliarUsage.turn.since(days.days.ago)
      .where.not(message_id: nil)
      .group(:message_id)
      .order(Arel.sql("SUM(cost_micros) DESC"))
      .limit(limit)
      .sum(:cost_micros)

    if rows.empty?
      puts "No recorded Familiar turns in the last #{days} days."
      next
    end

    puts banner("Priciest Familiar turns — last #{days} days")
    Message.where(id: rows.keys).index_by(&:id).then { |msgs|
      rows.each { |message_id, cost|
        body = msgs[message_id]&.body.to_s.gsub(/\s+/, " ")
        puts format("%10s  %s", Familiar::Oracle::Pricing.format_micros(cost), body.truncate(90))
      }
    }
  end

  # The spend survives this: every call was written to the usage spool as it
  # happened, so clearing the local rows drops the conversation, not the money.
  desc "Delete the eval conversations and their usage rows"
  task eval_clear: :environment do
    convos = Conversation.evals
    spend  = FamiliarUsage.eval.spend_micros
    rows   = FamiliarUsage.eval.count
    messages = Message.where(conversation_id: convos.select(:id)).count

    FamiliarUsage.eval.delete_all
    convos.destroy_all # takes their messages with them

    puts "Cleared #{messages} eval messages and #{rows} usage rows " \
         "(#{Familiar::Oracle::Pricing.format_micros(spend)} of recorded spend)."
  end

  # ---- internals -----------------------------------------------------------

  # Everything about a probe that can be checked without spending anything.
  #
  # A `needs:` that no longer names a real precondition silently becomes "not
  # answerable" forever; a `run:` on a talent that isn't executable silently
  # verifies nothing. Both read as passing runs, which is the failure mode this
  # whole file exists to stop, so they fail here instead — free, and before the
  # first billed call.
  def probe_table_problems
    all = FAMILIAR_TALENT_PROBES.map { |name, entry|
      entry.is_a?(Hash) ? entry.merge(talent: name) : { say: entry, talent: name }
    } + FAMILIAR_EDGE_PROBES
    all += FAMILIAR_EDGE_PROBES.flat_map { |p| Array(p[:steps]) }

    out = []
    all.each { |probe|
      what = probe[:case] || probe[:talent] || probe[:say]
      if probe[:needs] && !FamiliarEvalNeeds.known?(probe[:needs])
        out << "#{what}: needs :#{probe[:needs]}, which isn't in lib/familiar_eval_needs.rb"
      end
      if probe[:run] && probe[:talent] && FAMILIAR_EVAL_EXECUTABLE.exclude?(probe[:talent])
        out << "#{what}: run: true on #{probe[:talent]}, which isn't in FAMILIAR_EVAL_EXECUTABLE"
      end
      out << "#{what}: effect: with no effect_label to report" if probe[:effect] && probe[:effect_label].blank?
      if probe[:effect]&.arity == 2 && probe[:baseline].nil?
        out << "#{what}: effect: takes a baseline and the probe has no baseline: to read one"
      end
      out << "#{what}: effect: without run: true, so nothing will have happened" if probe[:effect] && !probe[:run]
    }
    FAMILIAR_EDGE_PROBES.each { |probe|
      next if probe[:case].present? && probe[:note].present?

      out << "#{probe[:say] || probe[:steps]&.first&.dig(:say)}: an edge probe needs a case: and a note:"
    }
    out
  end

  # One world, built before anything is said and taken back down afterwards -
  # the same shape a spec's setup has, and for the same reason. Without it a
  # third of the sweep asks about records that aren't there, and reports the
  # answer as an unanswerable rather than as a pass or a fail.
  #
  # FAMILIAR_EVAL_WORLD=0 runs against whatever is really in the database, which
  # is what you want when the question is "does it work with MY data".
  def with_world(user)
    if ENV["FAMILIAR_EVAL_WORLD"] == "0"
      puts "\e[90mrunning against the real database — `needs:` probes will mostly be unanswerable\e[0m"
      return yield
    end

    world = FamiliarEvalWorld.build!(user)
    puts "\e[90mworld: #{world.summary.join(", ")}\e[0m"
    stats[:world] = world.summary
    yield
  ensure
    # In an ensure so an interrupt still cleans up. Anything a hard kill leaves
    # behind is on the manifest, and the next run sweeps it before building.
    puts "\e[90mworld: removed #{world.teardown!} records\e[0m" if world
  end

  # Every run ends here, scenarios included. A scenario run has no automatic
  # verdict to report, which was the reason it didn't write one — but "no
  # verdict" is exactly when a written-down transcript is worth having, because
  # the judging is the part a person (or an agent) still has to do, and doing it
  # from a terminal scrollback means doing it once and losing it.

  # Actually do the thing, so `effect:` has something to look at.
  #
  # A resolved call is a proposal descriptor and nothing more — the row appears
  # on screen with a checkbox and the work happens when it's tapped. Every
  # probe until now stopped at "which talent", which is the cheap half: it can't
  # tell a complete_chore that marked the chore from one that resolved to the
  # wrong chore and marked that instead.
  #
  # This is the tapping, in the same two moves ProposalExecutor makes: re-run
  # the confirm to get the resolved payload, then dispatch. Only inside the
  # rolled-back transaction a `steps:` probe runs in, and only for the talents
  # above.
  def execute_calls(user, conversation, calls)
    calls.each { |call| execute_call(user, conversation, call) }
  end

  # Per call, so a name the talent can't match stops that one and not the four
  # behind it.
  def execute_call(user, conversation, call)
    talent = Familiar::Talents[call[:name].to_sym]
    return if talent.nil? || FAMILIAR_EVAL_EXECUTABLE.exclude?(call[:name].to_sym)
    # A lookup already ran inside resolve_call. One that ACTS was only
    # resolved there (see stubbed_act) unless FAMILIAR_EVAL_LIVE let it through,
    # so a `run:` probe dispatches it here like any other.
    return if Familiar::Talents.answers?(talent) && (!Familiar::Talents.acts?(talent) || ENV["FAMILIAR_EVAL_LIVE"] == "1")

    args = Familiar::Talents.normalize_function_arguments(talent, call[:arguments])
    payload, errors = Familiar::Talents.validate_payload(talent, args, zone: Familiar::Day.zone(user))
    return if errors.any?

    ctx      = Familiar::TalentContext.new(user, conversation: conversation)
    confirm  = talent[:confirm].call(payload, ctx)
    resolved = payload.merge(confirm[:resolved] || {})
    # `count` dispatches that many times, exactly as ProposalExecutor does —
    # "took the recycling out twice" is two completions, and a single dispatch
    # would let an effect that counts them pass on half the work.
    times    = (resolved[Familiar::Talents::COUNT_ARG] || 1).to_i.clamp(1, 20)
    outcome  = nil
    times.times { outcome = Familiar::Talents.dispatch(talent, resolved, ctx) }

    call[:eval_ok] = false if outcome[:ok] == false
    call[:eval_error] ||= outcome[:error]
    puts "  \e[90m ran #{call[:name]}#{" x#{times}" if times > 1}#{" — #{outcome[:error]}" if outcome[:error]}\e[0m"
  rescue StandardError => e
    call[:eval_ok]    = false
    call[:eval_error] = e.message
    puts "  \e[33m! #{call[:name]} wouldn't run: #{e.class}: #{e.message}\e[0m"
  end

  # A probe that is several turns, each one starting from nothing.
  #
  # The question these answer is continuity: a term defined in one turn has to
  # be understood in the NEXT one, and the next one is a cold start — no
  # history, the prompt rebuilt from scratch — which is exactly what a /reset
  # is. So step one runs for real and step two is asked as though it had never
  # met the person.
  #
  # The whole probe sits in a transaction that is always rolled back, so a term
  # taught here is not taught for good. Two consequences worth knowing: the
  # thread messages for these turns roll back with it, so a steps probe leaves
  # nothing to scroll; and the usage rows are held back and written afterwards,
  # because the spend is real whatever happens to the rows.
  def run_isolated(user, probe)
    # Outside the transaction: created in it, it would roll back and take the
    # deferred usage rows with it.
    theme = probe[:theme] || "byte"
    convo = eval_conversation(user, theme)
    steps = probe[:steps].presence || [probe]

    defer_usage {
      ActiveRecord::Base.transaction {
        # A hearth probe talks to a hearth's own chat: the eval thread is made a
        # hearth, with the settings the probe names, for as long as the
        # transaction lasts.
        convo.update!(metadata: convo.metadata.to_h.merge("hearth" => true).merge(probe[:hearth].to_h)) if probe[:hearth]
        steps.each_with_index { |step, i|
          merged = probe.slice(:case, :note, :needs).merge(step)
          merged[:case] = "#{probe[:case]} · #{i + 1} of #{steps.length}" if steps.length > 1
          stats[:probe_index] += 1 if i.positive?
          # Seeded one turn before it's read, which for a relay is the only
          # time it counts as open.
          mark = convo.messages.maximum(:id).to_i
          step[:seed]&.call(user, convo)
          # What the seed said in the thread is the turn before this one, so
          # the model hears it the way production replays it.
          prior = convo.messages.where("id > ?", mark).order(:id).to_a
          @baseline = step[:baseline]&.call(user)
          # A `say:` that is a lambda is a seed the app builds, made here so it
          # is today's wording and not a copy that went stale in this file.
          merged[:say] = step[:say].call(user) if step[:say].respond_to?(:call)
          evaluate(merged[:say], user: user, theme: theme, probe: merged, prior: prior)
        }
        raise ActiveRecord::Rollback
      }
    }
  ensure
    # The rollback put the row back; this puts the loaded copy back with it, so
    # a hearth or a topic one probe gave the thread isn't carried into the next.
    convo&.reload if convo&.persisted?
    # And the person, for a seed that granted a feature: User.me is memoized
    # for the whole process, so its loaded copy would keep the grant.
    user.reload
  end

  # The seeded turns as History.build replays them: a turn from an earlier day
  # opens under a line naming that day, and weather said then is marked as
  # overtaken. Seeds stamped now are all today, and come back as they were.
  def replayed(prior, text, user)
    today = Familiar::Oracle::History.today_start(user, nil)
    rows  = prior.filter_map { |msg|
      item = Familiar::Oracle::History.item_for(msg, today: today)
      [msg, item] if item
    }
    now = Message.new(direction: :outbound, body: text, created_at: Time.current)
    Familiar::Oracle::History.with_days(rows + [[now, { role: :user, content: text }]], user, nil)
  end

  # Usage rows written after the transaction they were earned in, rather than
  # inside it. The tokens were spent either way and `familiar:cost` has to say so.
  def defer_usage
    @deferred_usage = []
    yield
  ensure
    pending = @deferred_usage
    @deferred_usage = nil
    Array(pending).each { |row| write_usage(row) }
  end

  def write_usage(row)
    FamiliarUsage.record!(row[:result], user: row[:user], kind: :eval, conversation: row[:conversation])
  rescue StandardError => e
    puts "  \e[33m! usage not recorded: #{e.class}: #{e.message}\e[0m"
  end

  def finish_report
    puts summary
    puts probe_summary

    md, json = FamiliarEvalReport.new(
      failures:   stats[:report],
      prose:      stats[:prose],
      transcript: stats[:transcript],
      unmet:      stats[:probe_unmet],
      skipped:    stats[:probe_skipped],
      passed:     stats[:probe_pass],
      world:      stats[:world],
    ).write!(at: Time.current)

    wrong = stats[:report].length + stats[:prose].length
    puts "\n\e[32mNothing mechanical to fix.\e[0m" if wrong.zero?
    puts "\n\e[1m#{wrong} to fix.\e[0m" if wrong.positive?
    puts "  #{md}   \e[90m← paste this into an agent\e[0m"
    puts "  #{json}"
  end

  def run_edge_probes(user, filter, count: false)
    # Includes the STEP sentences: a `steps:` probe has no `say` of its own, so
    # `eval_edges[plunge]` matched nothing and quietly ran no probes at all.
    probes = FAMILIAR_EDGE_PROBES.select { |p|
      haystack = [p[:talent], p[:case], p[:say], *Array(p[:steps]).map { |st| st[:say] }].join(" ")
      filter.blank? || haystack.include?(filter.to_s)
    }
    return puts "no edge case matches #{filter.inspect}" if probes.empty?

    stats[:probe_total] = probes.sum { |p| p[:steps]&.length || 1 } if count
    puts banner("#{probes.length} of them") if filter.present?
    probes.each { |probe|
      talent = (Familiar::Talents[probe[:talent]] unless probe[:talent].nil? || probe[:talent] == :none)
      if talent && !Familiar::Features.allows_talent?(user, talent)
        stats[:probe_skipped] << "#{probe[:talent]} (#{Familiar::Features.label_for(talent[:feature])} is off)"
        stats[:probe_total]   -= 1
        next
      end

      # The incident is printed with the probe rather than only on a failure:
      # reading what it did last time is most of what makes the reply legible.
      puts "\n\e[90m#{probe[:case]}: #{probe[:note]}\e[0m"
      run_probe(user, probe)
    }
  end

  # The probe a report row came from: an edge probe by its case, a talent probe
  # by the sentence it says. Carries the old verdict and its kind for the
  # sample to spread over.
  def failed_probe(row)
    found = (
      if row["case"].present?
        # A step of a multi-turn probe is reported as "case · 2 of 3", and the
        # whole probe is what gets re-asked.
        FAMILIAR_EDGE_PROBES.find { |p| p[:case] == row["case"].sub(/ · \d+ of \d+\z/, "") }
      else
        name, entry = FAMILIAR_TALENT_PROBES.find { |_, e| (e.is_a?(Hash) ? e[:say] : e) == row["said"] }
        name && (entry.is_a?(Hash) ? entry.merge(talent: name) : { say: entry, talent: name })
      end
    )
    found && found.merge(was: row["detail"].to_s.truncate(90), kind: failure_kind(row["detail"].to_s))
  end

  def failure_kind(detail)
    case detail
    when /no talent at all/     then :picked_nothing
    when /only looked/          then :only_looked
    when /called |; called/     then :wrong_talent
    when /\) — |came back|nothing landed/ then :wrong_arguments
    else :wrong_words
    end
  end

  # Round-robin across kinds, each kind's own order kept, until `count`.
  def spread_sample(probes, count)
    queues = probes.group_by { |p| p[:kind] }.values
    out = []
    while out.length < count && queues.any?(&:any?)
      queues.each { |queue| out << queue.shift if queue.any? && out.length < count }
    end
    out
  end

  # One probe, however many turns it takes.
  #
  # Most are a single message against the standing world. A probe that seeds
  # something of its own, runs its calls for real, or spans several turns needs
  # those writes visible to itself and to nothing afterwards, so it goes in a
  # transaction that is always rolled back.
  def run_probe(user, probe)
    stats[:probe_index] += 1
    return run_isolated(user, probe) if isolated?(probe)

    say = probe[:say].respond_to?(:call) ? probe[:say].call(user) : probe[:say]
    evaluate(say, user: user, probe: probe.merge(say: say))
  end

  def isolated?(probe)
    probe[:steps].present? || probe[:seed] || probe[:run] || probe[:effect] || probe[:hearth]
  end

  # A run's own state, cleared at the top of every task.
  #
  # Rake tasks memoize into the file's main object, which is fine for one
  # invocation per process and wrong the moment there are two: a second run in
  # the same process inherited the first one's counters AND its memoized eval
  # conversation, which by then could be a row that no longer existed.
  def reset_run!
    @stats = nil
    @eval_conversations = nil
    @deferred_usage = nil
    @baseline = nil
  end

  def stats
    @stats ||= {
      turns:         0,
      tool_calls:    0,
      no_talent:       0,
      elapsed:       0.0,
      cost_micros:   0,
      flags:         [],
      probe_pass:    0,
      probe_fail:    [],
      probe_unmet:   [],
      probe_skipped: [],
      probe_total:   0,
      probe_index:   0,
      report:        [],
      prose:         [],
      transcript:    [],
      last_reply:    nil,
    }
  end

  def evaluate(text, user: User.me, theme: "byte", probe: nil, prior: [])
    convo  = eval_conversation(user, theme)
    client = eval_client
    # The same two stages production offers (Familiar::TalentIndex): every talent by
    # name and summary first, and its full schema only once the model has
    # opened it - so a
    # probe is scored on whether the talent can be FOUND from its summary, which
    # is the whole question. Scoped to the acting user, so an eval run as
    # someone with a feature switched off scores what they'd actually get.
    loaded = Set.new
    # A client with no second stage gets every talent opened from the start, so
    # a call with no arguments is a call rather than a pick.
    if client.try(:opens_everything?)
      indexed = Familiar::TalentIndex.indexed(user: user, conversation: convo)
      loaded.merge(indexed.map { |talent| talent[:name] })
    end
    # The conversation's theme carries its own voice now, so a Moss run gets
    # Chelsea's regardless of which user is acting.
    # A Today runs as production's does: the briefing prompt, and nothing on
    # offer to call.
    briefing = probe.present? && probe[:briefing].present?
    # What a standing reminder's turn is kept from seeing.
    leave_out = Array(probe && probe[:leave_out])
    instructions = Familiar::Personality.for(
      user,
      conversation: convo,
      at_glance:    { user: user.first_name },
      briefing:     briefing,
      held_ideas:   leave_out.exclude?(:stashed_ideas),
    )
    readers = [
      Familiar::Oracle::ContextTalent,
      Familiar::Oracle::SummonsTalent,
      Familiar::Oracle::ImageTalent,
      Familiar::Oracle::AttunementTalent,
    ].to_h { |talent| [talent::NAME, talent.new(user, convo)] }
    if leave_out.any?
      readers[Familiar::Oracle::ContextTalent::NAME] = (
        Familiar::Oracle::ContextTalent.new(user, convo, seeded: true, leave_out: leave_out)
      )
    end

    # Each scenario is judged on its own, so the model only ever sees this one
    # message — the persisted thread is a record of the run, not its history.
    # A probe's own seeded turns are the exception: they are the conversation
    # the sentence answers.
    inbound = persist_prompt(convo, user, text)
    bubble  = persist_reply(convo, user, inbound)

    # A Today hears only its own day of the thread, as production's does.
    prior = Familiar::Oracle::History.only_today(prior, user, nil) if briefing
    input = replayed(prior, text, user)
    # The request-read directive Turn adds, so a probe sees what production does.
    teaching = Familiar::Oracle::Turn.teaching_directive(text)
    input  += [{ role: :developer, content: teaching }] if teaching
    dated   = Familiar::Oracle::Turn.next_day_directive(text, user: user)
    input  += [{ role: :developer, content: dated }] if dated
    own     = Familiar::Oracle::Turn.own_spell_directive(text, user: user)
    input  += [{ role: :developer, content: own }] if own
    screen  = Familiar::Oracle::Turn.screen_directive(text)
    input  += [{ role: :developer, content: screen }] if screen
    going   = Familiar::Oracle::Turn.go_directive(text)
    input  += [{ role: :developer, content: going }] if going
    again   = Familiar::Oracle::Turn.repeat_directive(text)
    input  += [{ role: :developer, content: again }] if again
    asked   = Familiar::Oracle::Turn.asked_done_directive(text)
    input  += [{ role: :developer, content: asked }] if asked
    said    = inbound || Message.new(direction: :outbound, body: text)
    picture = Familiar::Oracle::Turn.picture_directive(said, before: prior.last)
    input  += [{ role: :developer, content: picture }] if picture
    started = Time.current
    reply   = String.new(encoding: "UTF-8")
    calls   = []

    # Mirrors Familiar::Oracle::Turn#converse, minus persistence and side effects: the
    # model calls a tool and stays quiet, the call is answered, and it speaks on
    # the round after. A turn that needs no tool ends in one call.
    spoken   = nil
    rounds   = 0
    loads    = 0
    steadies = 0
    nudged   = false
    seen   = Set.new
    hold   = nil
    loop do
      rounds += 1
      tools  = []
      tools  = Familiar::TalentIndex.schemas(user: user, loaded: loaded, conversation: convo) unless briefing
      result = client.stream(instructions: instructions, input: input, tools: tools)
      # Before the ok check: a failed or truncated response still consumed
      # tokens and still bills.
      record_usage(result, user, convo, bubble)
      unless result[:ok]
        spoken = "[ERROR: #{result[:error]}]"
        break
      end

      round_text = result[:text].to_s.strip
      # Last round wins, and a discarded lead-in is not fed back - same as Turn.
      spoken = round_text if round_text.present?
      # Opening a talent is the model PICKING it, and a probe is scored on the
      # real call made after - otherwise `avoid:` and `once:` would count the
      # pick as a call of its own, and picking the right talent and then never
      # using it would pass.
      opening = result[:tool_calls].select { |call| Familiar::TalentIndex.opening?(call[:name], call[:arguments], loaded: loaded) }
      calls.concat(result[:tool_calls] - opening)

      if result[:tool_calls].empty?
        # Mirrors Turn#empty_wait?: a reply whose only calls are waits holding
        # nothing gets one round to make the call they were for.
        acting = calls.reject { |c| readers.key?(c[:name].to_sym) }
        if !nudged && acting.any? && acting.all? { |c| Familiar::Oracle::Turn.queues_rest?(c[:name], c[:arguments]) }
          nudged = true
          input += [{ role: :developer, content: Familiar::Oracle::Turn::EMPTY_WAIT_NUDGE }]
          next
        end

        # Mirrors Turn: a reply claiming an action nothing backs up buys exactly
        # one corrective round to go make the call it skipped. A lookup isn't
        # an action - Turn asks whether anything was PROPOSED, and reading the
        # context proposes nothing.
        break if nudged || calls.any? { |c| FAMILIAR_EVAL_READERS.exclude?(c[:name].to_sym) }
        # Nor is a Today: production doesn't read one for claims.
        break if briefing

        nudge = eval_nudge(text, spoken.to_s, user, looked: calls.any?)
        break if nudge.nil?

        nudged = true
        input += [{ role: :developer, content: nudge }]
        next
      end
      # Same allowance as Turn: a round that only opened talents isn't one of the six.
      only_loaded = opening.length == result[:tool_calls].length
      if only_loaded && loads < Familiar::TalentIndex::MAX_LOAD_ROUNDS
        loads  += 1
        rounds -= 1
      end
      break if rounds >= Familiar::Oracle::Turn::MAX_ROUNDS + steadies

      prior = seen.dup
      hold ||= eval_hold(result[:tool_calls] - opening)
      outputs = {}
      result[:tool_calls].each do |call|
        output = (
          if opening.include?(call)
            JSON.generate(Familiar::TalentIndex.open(call[:name], loaded: loaded))
          elsif eval_held?(call, hold, readers)
            JSON.generate(
              status: "held",
              note:   "NOT done now. It runs when #{hold[:holder][:name]} does.",
            )
          else
            eval_talent_output(call, readers, user, convo, prior, seen, said: text)
          end
        )
        outputs[call[:call_id]] = output
        input += [
          {
            type:      :function_call,
            call_id:   call[:call_id],
            name:      call[:name].to_s,
            arguments: JSON.generate(call[:arguments]),
          },
          { type: :function_call_output, call_id: call[:call_id], output: output },
        ]
      end
      # Mirrors Turn: a round in which every call put something new on the card
      # doesn't count toward the cap, up to MAX_STEADY_ROUNDS of them.
      steady = (result[:tool_calls] - opening).then { |acting|
        acting.any? && acting.all? { |call| eval_steady?(call, outputs[call[:call_id]], readers) }
      }
      steadies += 1 if steady && steadies < Familiar::Oracle::Turn::MAX_STEADY_ROUNDS
    end
    body, mood = displayed(spoken)
    reply << body
    finish_reply(bubble, reply.strip, calls)

    # Before the verdict, because `effect:` asks the database whether the thing
    # actually happened and nothing has happened yet.
    execute_calls(user, convo, calls) if probe && probe[:run]

    elapsed = Time.current - started
    record(calls, elapsed)
    report(text, reply.strip, calls, elapsed, bubble, probe, mood, user)
  rescue StandardError => e
    # With the frame. Thirty-four turns of one run died on the same line and the
    # message alone ("undefined method for [...]:Array") took a long time to
    # place — a crashed turn is already the most expensive kind to debug,
    # because it's the one with no probe output under it at all.
    where = e.backtrace.grep(%r{/(app|lib)/}).first(3).map { |l| l.sub(Rails.root.to_s + "/", "") }
    puts "  \e[31mCRASHED\e[0m #{e.class}: #{e.message}"
    where.each { |line| puts "    \e[90m#{line}\e[0m" }
  ensure
    client.finish if client.respond_to?(:finish)
  end

  # The model production's turns use: Claude Code on the Mac Mini, through the
  # same client, with no fallback so a miss is Claude's. OpenAI only answers a
  # production turn the Mini can't, so `FAMILIAR_EVAL_MODEL=gpt-5.4-mini` is for
  # checking that backup, not the default. Each round's timings go to
  # tmp/familiar_eval/mini_rounds.jsonl.
  def eval_client
    model = ENV["FAMILIAR_EVAL_MODEL"].to_s
    return Familiar::Oracle::Client.new(model: model) if model.start_with?("gpt-")

    Familiar::Oracle::ClaudeClient.new(
      model:      model,
      url:        ENV.fetch("FAMILIAR_EVAL_MINI_URL", "http://wildcats-mini:8788"),
      rounds_log: Rails.root.join("tmp/familiar_eval/mini_rounds.jsonl").to_s,
    )
  end

  # Mirrors Turn#note_holder: a `then_run_rest` call holds every acting call
  # after it, and the do-it-now calls just before it in the same round. Those
  # are answered as held, so the reply isn't written over a claim they ran.
  def eval_hold(calls)
    index = calls.index { |c|
      talent = Familiar::Talents[c[:name]]
      talent && Familiar::Talents.holds_rest?(talent, (c[:arguments] || {}).transform_keys(&:to_sym))
    }
    index && { holder: calls[index], before: calls[...index].to_set { |c| c[:call_id] } }
  end

  # Turn#held?, against the hold above.
  def eval_held?(call, hold, readers)
    return false if hold.nil? || call[:call_id] == hold[:holder][:call_id]

    name = call[:name].to_sym
    return false if readers.key?(name) || Familiar::SideEffects.handles?(name)

    before = hold[:before].include?(call[:call_id])
    return false if before && Familiar::Talents::IMMEDIATE_ACTION_TALENTS.exclude?(name)

    talent = Familiar::Talents[name]
    return false if talent.nil? || Familiar::Talents.internal?(talent) || !Familiar::Talents.ritual_step?(talent)
    return false if Familiar::Talents.answers?(talent) && !Familiar::Talents.acts?(talent)
    if Familiar::Oracle::Turn::SCHEDULING_TALENTS.include?(name)
      return Familiar::Oracle::Turn.queues_rest?(name, call[:arguments])
    end

    true
  end

  # The corrective round, as far as this harness can mirror it.
  #
  # Turn spends ONE round on whichever of half a dozen arms trips first. Most
  # read the reply and are pure functions of text; the rest need a live
  # conversation (a disputed action, a dispel regret) and can't be staged here.
  # The ones below are the ones that can, and leaving an arm out reads as
  # Familiar being wrong or right when production would have gone the other way:
  # without the camera arm, "show me the last person that rang the doorbell"
  # answered from a sensor reading was scored a miss, when production would
  # have stopped it and pointed at the camera sigil.
  #
  # `looked` is whether the turn read anything, which is all a call can be by
  # the time this is asked.
  def eval_nudge(asked, spoken, user, looked:)
    turn     = Familiar::Oracle::Turn
    question = turn.state_question?(asked)
    # Turn#answered_from_record?: a question answered from what it looked up.
    return turn::RETRY_NUDGE if turn.unbacked_claim(spoken) && !(looked && question)
    return turn::UNFILED_OFFER_NUDGE if turn.unfiled_offer?(spoken)
    return turn::POINTER_NUDGE if spoken.strip.match?(turn::DANGLING_POINTER_RX)
    return eval_camera_nudge(user) if camera_look?(asked, user)
    return turn::TRAILING_OFFER_NUDGE if turn.trailing_offer?(spoken) && !question

    nil
  end

  def camera_look?(asked, user)
    looked = Familiar::Oracle::Turn::CAMERA_LOOK_RX.match?(asked.to_s)
    scened = Familiar::Oracle::Turn::CAMERA_SCENE_RX.match?(asked.to_s)
    return false unless looked || scened
    return false if asked.to_s.match?(Familiar::Oracle::Turn::CAMERA_WATCH_RX)

    camera_sigils(user).any?
  end

  def camera_sigils(user)
    @camera_sigils ||= {}
    @camera_sigils[user.id] ||= Spell.where(user: user, familiar_enabled: true, enabled: true).select { |spell|
      spell.name.to_s.match?(/camera/i) && Familiar::Talents.sigil_attunement?(spell.attunement)
    }.map(&:name)
  end

  def eval_camera_nudge(user)
    names = camera_sigils(user).map { |n| "`#{n}`" }.to_sentence
    <<~TXT
      STOP. They asked to SEE something, and a camera is what shows it.

      #{names} #{"is".pluralize(camera_sigils(user).length)} in your `sigils` index right now. Call `cast_spell` with `expect_result: true` and answer from what comes back.
    TXT
  end

  # What the person would actually have SEEN, and the face it set on the way.
  #
  # A leading `[[mood:happy]]` USED to be the supported protocol - Turn read it,
  # applied the expression and stripped it - and this harness doesn't go through
  # Turn, so it was judging text nobody would ever be shown: 18 of 26 turns
  # flagged "stray marker" for a marker production consumed.
  #
  # Nothing consumes one now (Familiar::Sentiment chooses the face by reading the
  # conversation), and nothing asks for one either. A marker that still turns up
  # is genuinely stray output and production strips it as such, so the harness
  # says so too - and one appearing at all means some prompt section is still
  # teaching the retired protocol, which is worth being told about.
  def displayed(text)
    [Familiar::Oracle::Turn.normalize_dashes(text.to_s), nil]
  end

  # What the model gets back for each call. Reads return real context, and
  # everything else goes through the SAME resolver production uses
  # (Familiar::Oracle::Turn.resolve_talent), so an eval sees the real "no chore matches
  # that" errors. Resolving stops short of executing, so an eval still never
  # logs a chore or messages a partner for real.
  # A call that put something new on the card, or a "Which one?" in front of
  # them: an acting talent that resolved, wasn't a repeat, and isn't for later.
  def eval_steady?(call, output, readers)
    name = call[:name].to_sym
    return false if readers.key?(name)
    return false unless Familiar::Talents.known?(name)
    return false if Familiar::Talents.answers?(Familiar::Talents[name])

    parsed = JSON.parse(output.to_s) rescue {}
    parsed = {} unless parsed.is_a?(Hash)
    return true if parsed["asked_choice"]

    %w[failed duplicate held queued].exclude?(parsed["status"].to_s) && parsed["ok"] != false
  end

  def eval_talent_output(call, readers, user, conversation, prior, seen, said: nil)
    name = call[:name].to_sym
    reader = readers[name]
    return reader.call(call[:arguments]) if reader
    return JSON.generate({ ok: true }) if Familiar::SideEffects.handles?(name)

    talent = Familiar::Talents[name]
    return JSON.generate({ ok: false, error: "no talent named #{name}" }) if talent.nil?

    # A call carrying its own time is held for then in production, and told
    # so - answered here as having run, the model says "done" over it.
    timing = (call[:arguments] || {}).transform_keys(&:to_sym).slice(*Familiar::Talents::TIMING_ARGS).compact_blank
    if timing.any? && Familiar::Talents::IMMEDIATE_ACTION_TALENTS.include?(name)
      return JSON.generate(status: "queued", note: Familiar::Oracle::Turn::LATER_AT_NOTE)
    end

    # An ANSWERING talent runs inside resolve_call - that's what makes it an
    # answer - and the handful that also `act` really do the thing: print_again
    # puts a file on the printer, cast_spell starts the car. An eval is
    # scoring which talent got picked, and this file has always said nothing is
    # executed, so those are answered as though they had run. FAMILIAR_EVAL_LIVE=1
    # to let them through when the point is the round trip itself.
    if Familiar::Talents.acts?(talent) && ENV["FAMILIAR_EVAL_LIVE"] != "1"
      return JSON.generate(note_outcome(call, stubbed_act(talent, call, user, conversation, said: said)))
    end

    result, signature = Familiar::Oracle::Turn.resolve_call(
      talent,
      call,
      user:         user,
      conversation: conversation,
      said:         said,
    )
    # Same cross-round repeat detection Turn does, so an eval doesn't report a
    # duplicate call that production would have ignored.
    return JSON.generate(Familiar::Oracle::Turn::DUPLICATE_ACK) if signature && prior.include?(signature)

    seen << signature if signature
    JSON.generate(note_outcome(call, result))
  end

  # An acting talent, resolved for real and stopped short of the thing it does.
  #
  # This used to hand back `note: "(eval) resolved but not run"`, and the model
  # read that exactly as written: "turn the fan to low" came back with the
  # right talent and the reply "Hmm, that one didn't actually land." The harness
  # was manufacturing the failure it was there to detect.
  #
  # So the confirm runs — it's a pure lookup, which is why ProposalBuilder can
  # re-run it later — and a call that RESOLVES reads as success. A fuzzy name
  # that matches nothing, or matches two things, still comes back as the error
  # it really is, which is the half worth keeping.
  #
  # The guard runs too, with what they said, as it does in Turn: a call
  # production refuses has to come back refused here, or the model is never
  # told and goes no further.
  def stubbed_act(talent, call, user, conversation, said: nil)
    args = Familiar::Talents.normalize_function_arguments(talent, call[:arguments])
    payload, errors = Familiar::Talents.validate_payload(talent, args, zone: Familiar::Day.zone(user))
    return { ok: false, error: errors.join("; ") } if errors.any?

    ctx     = Familiar::TalentContext.new(user, conversation: conversation, said: said)
    confirm = talent[:confirm].call(payload, ctx)
    begin
      talent[:guard]&.call(payload.merge(confirm[:resolved] || {}), ctx)
    rescue StandardError => e
      return { ok: false, status: "failed", guarded: true, error: e.message }
    end
    { ok: true, status: "ok", ran: true, summary: confirm[:summary].to_s.presence }.compact
  rescue StandardError => e
    { ok: false, error: e.message }
  end

  # Hangs the outcome off the call itself, so a verdict can tell a talent that
  # was reached from a talent that was reached and then failed.
  def note_outcome(call, result)
    shape = result.is_a?(Hash) ? result : {}
    call[:eval_ok]      = shape[:ok] != false && shape["ok"] != false
    call[:eval_error]   = shape[:error] || shape["error"]
    # Refused before anything happened. Often the honest answer ("nothing is
    # running"), so it isn't a broken call - but its arguments reached no one.
    call[:eval_refused] = [shape[:status], shape["status"]].map(&:to_s).include?("failed")
    # Refused by the talent's own guard, which is production stopping the very
    # call an `avoid:` names, so it ran nothing and isn't the miss.
    call[:eval_guarded] = shape[:guarded] == true
    result
  end

  def persist?
    ENV["FAMILIAR_EVAL_PERSIST"] != "0"
  end

  # One reusable thread per user+theme, so runs accumulate into something you can
  # scroll rather than scattering. Flagged `eval` in metadata: Conversation
  # keeps these out of `default_for`, so topping the list by recency can't make
  # an eval run start catching real inbound messages.
  def eval_conversation(user, theme)
    return scratch_conversation(user, theme) unless persist?

    @eval_conversations ||= {}
    @eval_conversations[[user.id, theme.to_s]] ||= (
      # `theme_chosen`, or the new thread takes the account's default pet and
      # the run talks in that voice whatever theme it asked for. The update puts
      # right a thread made before that.
      name = "Eval · #{theme.to_s.capitalize}"
      found = user.conversations.evals.find_by(name: name)
      found&.update!(familiar_theme: theme) unless found&.familiar_theme == theme.to_s
      found || user.conversations.create!(
        name: name, mode: :familiar, familiar_theme: theme, theme_chosen: true, metadata: { "eval" => true },
      )
    )
  end

  # Used when persistence is off. `new` (not `create!`) so nothing can leak into
  # the real thread list even if a callback fires.
  def scratch_conversation(user, theme)
    Conversation.new(
      user:                user,
      mode:                :familiar,
      familiar_theme:      theme,
      familiar_expression: "neutral",
      metadata:            { "eval" => true },
    )
  end

  # The scenario, as though the person had typed it.
  def persist_prompt(convo, user, text)
    return nil unless persist?

    convo.messages.create!(
      user: user, direction: :outbound, state: :sent, body: text,
      metadata: { "source" => "eval" }
    )
  end

  # Minted before the loop, exactly like Turn does, so per-round usage rows have
  # a message to hang off and `familiar:cost_top` can rank eval turns too.
  def persist_reply(convo, user, inbound)
    return nil unless persist?

    convo.messages.create!(
      user: user, direction: :inbound, state: :streaming, body: "…",
      metadata: { "kind" => "familiar", "source" => "eval", "in_reply_to" => inbound&.id }.compact
    )
  end

  def finish_reply(reply, spoken, calls)
    return if reply.nil?

    reply.update!(
      state:        :delivered,
      body:         spoken.to_s.presence || "(no prose)",
      delivered_at: Time.current,
      metadata:     reply.metadata.merge(
        "usage"      => FamiliarUsage.rollup_for_message(reply),
        "eval_calls" => calls.map { |c| { "name" => c[:name].to_s, "arguments" => c[:arguments] } },
      ).compact,
    )
    # A quiet second line listing what it reached for. Worded as "would call"
    # because nothing was executed — an eval that reads like a receipt would be
    # claiming things happened that didn't.
    return if calls.empty?

    reply.conversation.messages.create!(
      user:         reply.user,
      direction:    :inbound,
      state:        :delivered,
      body:         "would call: #{calls.map { |c| "#{c[:name]}(#{(c[:arguments] || {}).to_json})" }.join("  ")}",
      metadata:     { "kind" => "familiar_receipt", "source" => "eval" },
      delivered_at: Time.current,
    )
  end

  def record_usage(result, user, convo, reply)
    return unless persist?
    # Inside a rolled-back steps probe: held and written once it's over.
    return @deferred_usage << { result: result, user: user, conversation: convo } if @deferred_usage

    FamiliarUsage.record!(result, user: user, kind: :eval, conversation: convo, message: reply)
  rescue StandardError => e
    puts "  \e[33m! usage not recorded: #{e.class}: #{e.message}\e[0m"
  end

  def record(calls, elapsed)
    stats[:turns]      += 1
    stats[:tool_calls] += calls.length
    stats[:no_talent]    += 1 if calls.empty?
    stats[:elapsed]    += elapsed
  end

  def report(prompt, reply, calls, elapsed, bubble=nil, probe=nil, mood=nil, user=nil)
    counter = "[#{stats[:probe_index]}/#{stats[:probe_total]}] " if probe && stats[:probe_total].positive?
    puts
    puts "\e[36m▸ #{counter}#{"#{probe[:talent]}: " if probe && probe[:talent]}#{prompt}\e[0m"
    puts "  \e[90mwant: #{probe[:want]}\e[0m" if probe && probe[:want].present?
    puts "  #{reply.presence || "(no prose)"}"
    puts "  \e[90m face: #{mood}\e[0m" if mood.present?

    if calls.any?
      calls.each { |c|
        # `reply` is already printed above as the spoken line; showing it again in
        # the args just buries the actual arguments.
        args = (c[:arguments] || {}).except(Familiar::Talents::REPLY_ARG.to_s)
        puts "  \e[35m→ #{c[:name]}(#{args.to_json})\e[0m"
      }
    else
      puts "  \e[90m→ no tool calls\e[0m"
    end

    flags = warnings(reply, calls)
    flags.each { |w|
      puts "  \e[33m! #{w}\e[0m"
      stats[:flags] << w
    }
    stats[:last_reply] = reply
    transcribe(prompt, reply, calls, probe, mood, flags)
    verdict(probe, calls, user) if probe && probe[:talent]

    # Per-scenario cost, so an expensive one is obvious as it scrolls past
    # rather than only in the total at the end.
    cost = bubble && FamiliarUsage.where(message_id: bubble.id).spend_micros
    stats[:cost_micros] += cost.to_i if cost
    money = cost ? "  #{Familiar::Oracle::Pricing.format_micros(cost)}" : ""
    puts "  \e[90m#{elapsed.round(2)}s#{money}\e[0m"
  end

  # Every turn goes down, whether or not anything about it could be checked
  # automatically.
  #
  # A talent probe gets a verdict. A scenario gets `want:` and a person's
  # judgement, and that judgement IS the scenario run — before this, a run
  # printed 26 replies, scrolled away, and left the report with nothing to say
  # about any of them. Written down, the same material goes into the report as
  # a transcript an agent can read against what a pass looks like.
  def transcribe(prompt, reply, calls, probe, mood, flags)
    row = {
      "said"   => prompt,
      "want"   => probe && probe[:want],
      "reply"  => reply.presence,
      "mood"   => mood,
      "calls"  => calls_phrase(calls).presence,
      "flags"  => flags,
      "talent" => probe && probe[:talent]&.to_s,
    }.compact
    stats[:transcript] << row
    stats[:prose] << row if flags.any?
  end

  def calls_phrase(calls)
    calls.map { |c|
      "#{c[:name]}(#{(c[:arguments] || {}).except(Familiar::Talents::REPLY_ARG.to_s).to_json})"
    }.join("  ")
  end

  # Did that sentence reach the talent it was written for? A near miss is the
  # interesting result and gets named: reaching for `schedule_reminder` when the
  # person asked for a rhythm is a wrong answer that reads perfectly.
  def verdict(probe, calls, user=nil)
    user  ||= User.me
    probe   = either(probe, calls, user)
    named   = calls.map { |c| c[:name].to_sym }
    acting  = named - FAMILIAR_EVAL_READERS
    quiet   = probe[:talent] == :none
    missed  = (quiet ? [] : [probe[:talent], *Array(probe[:with])] - named)
    wrong   = Array(probe[:avoid]) & calls.reject { |c| c[:eval_guarded] }.map { |c| c[:name].to_sym }
    wrong  += acting - Array(probe[:allow]) if quiet
    line    = "#{quiet ? "no talent" : probe[:talent]} — #{probe[:say]}"
    shape   = out_of_order(probe, named) + repeated(probe, calls) + bad_args(probe, calls) +
      broken_calls(probe, calls) + unmatched_reply(probe) + missed_effect(probe, user)

    if missed.empty? && wrong.empty? && shape.empty?
      stats[:probe_pass] += 1
      landed = " and it landed" if probe[:effect]
      puts "  \e[32m✓ #{quiet ? "asked instead of guessing" : "reached #{probe[:talent]}"}#{landed}\e[0m"
      return
    end

    instead = acting.presence
    # "looked and didn't act" is its own outcome and used to print as a bare
    # "missed move_reminder", which reads like nothing happened at all. Reading
    # the context and then declining to act is the most common near-miss there
    # is, and naming it is what separates "couldn't find the talent" from
    # "couldn't find the record".
    looked  = (named & FAMILIAR_EVAL_READERS).presence
    detail  = [
      ("missed #{missed.join(", ")}" if missed.any?),
      ("called #{wrong.join(", ")} instead" if wrong.any?),
      ("called #{instead.join(", ")}" if wrong.empty? && missed.any? && instead),
      ("no talent at all" if named.empty? && !quiet),
      ("only looked (#{looked.join(", ")}) and left it there" if missed.any? && instead.nil? && looked),
      *shape,
    ].compact.join("; ")

    # A miss on a probe whose precondition genuinely isn't there says nothing
    # about the description — there was no idea to defer, and no argument to
    # get right: a choice the task doesn't offer can't be picked.
    #
    # `needs:` is a KEY into FamiliarEvalNeeds now, and FamiliarEvalNeeds goes and
    # LOOKS. It was a sentence taken on trust, which was fine while the
    # preconditions really were absent and became wrong the moment the world
    # started building them: the 21 Aug run filed ten real failures — the
    # recycling chore, the tomato reminder, the greenhouse idea — as missing
    # data that was in the database while it said so.
    if probe[:needs]
      met = FamiliarEvalNeeds.met(probe[:needs], user)
      if met != true
        why  = FamiliarEvalNeeds.label(probe[:needs])
        why += " — live state, nothing to seed" if met.nil?
        stats[:probe_unmet] << "#{line} (needs #{why})"
        puts "  \e[33m? #{detail} — needs #{why}\e[0m"
        return
      end
    end

    stats[:probe_fail] << "#{line} → #{detail}"
    # The same failure again, with everything a person (or an agent) would
    # otherwise have to go and look up: what it said while doing the wrong
    # thing, the arguments it passed, and the file that owns the wording that
    # decided. See FamiliarEvalReport.
    stats[:report] << {
      "expected" => (quiet ? "no talent" : probe[:talent].to_s),
      "said"     => probe[:say],
      "wanted"   => wanted_phrase(probe),
      "detail"   => detail,
      "calls"    => calls_phrase(calls),
      "case"     => probe[:case],
      "note"     => probe[:note],
      "files"    => talent_files(probe),
      "reply"    => stats[:last_reply],
      "needs"    => (FamiliarEvalNeeds.label(probe[:needs]) if probe[:needs]),
    }.compact
    puts "  \e[31m✗ #{detail}\e[0m"
  end

  # The probe as its `or:` reads it when that is the path the turn took, so the
  # verdict below is scored against the way it actually got it right.
  #
  # `or:` takes one alternative or a list of them: several ways of getting
  # the same thing done can all be right.
  def either(probe, calls, user)
    return probe if probe[:or].nil?

    alternatives(probe).find { |other| clean?(other, calls, user) } || probe
  end

  def alternatives(probe)
    Array.wrap(probe[:or]).map { |alt| probe.except(:or).merge(alt) }
  end

  def clean?(probe, calls, user)
    named = calls.map { |c| c[:name].to_sym }
    quiet = probe[:talent] == :none
    missed = quiet ? [] : [probe[:talent], *Array(probe[:with])] - named
    wrong = Array(probe[:avoid]) & calls.reject { |c| c[:eval_guarded] }.map { |c| c[:name].to_sym }
    wrong += (named - FAMILIAR_EVAL_READERS) - Array(probe[:allow]) if quiet
    shape = out_of_order(probe, named) + repeated(probe, calls) + bad_args(probe, calls) +
      broken_calls(probe, calls) + unmatched_reply(probe) + missed_effect(probe, user)
    missed.empty? && wrong.empty? && shape.empty?
  end

  def wanted_phrase(probe)
    return "no talent at all — the request is ambiguous and the answer is a question" if probe[:talent] == :none

    [
      [probe[:talent], *Array(probe[:with])].compact.join(" + "),
      ("exactly once" if probe[:once]),
      ("in that order" if probe[:order].present?),
      ("carrying #{probe[:args].values.map(&:to_json).join(", ")}" if probe[:args].present?),
      ("never carrying #{probe[:never_args].values.map(&:to_json).join(", ")}" if probe[:never_args].present?),
      ("and never #{Array(probe[:avoid]).join(", ")}" if probe[:avoid].present?),
      ("or else #{alternatives(probe).map { |alt| wanted_phrase(alt) }.join(", or else ")}" if probe[:or]),
    ].compact.join(", ")
  end

  # Where the wording that decided this actually lives. Every talent named in the
  # probe, not only the expected one: a sentence that reaches the wrong talent is
  # a boundary between two descriptions, and it is as often the other one that
  # claims too much.
  def talent_files(probe)
    named = [probe[:talent], *Array(probe[:with]), *Array(probe[:avoid])].compact.uniq
    named.filter_map { |name|
      path = "app/service/familiar/talents/#{name}.rb"
      path if Rails.root.join(path).exist?
    }
  end

  # The right talent, called, and answered with an error.
  #
  # This was scoring as a pass, which is how "turn the fan to low" came back
  # green while the reply said "that one didn't actually land". Talent selection
  # was right and nothing else was: the call was made, the resolver couldn't
  # find the sigil, and the probe reported success. A probe that can't
  # actually run its talent is measuring nothing, and almost always the fix is a
  # missing record rather than a word in a description.
  def broken_calls(probe, calls)
    wanted = [probe[:talent], *Array(probe[:with])].compact
    calls.each_with_index.filter_map { |call, i|
      next unless wanted.include?(call[:name].to_sym)
      next if call[:eval_ok] != false
      # A refusal read and acted on: the same talent called again, and landing.
      landed = calls[(i + 1)..].any? { |later| later[:name] == call[:name] && later[:eval_ok] != false }
      next if landed

      "#{call[:name]} came back: #{call[:eval_error].to_s.truncate(120)}"
    }
  end

  # What it SAID, for the turns where the words are the point — a term defined
  # a moment ago has to come back understood, and "I don't know that one" is
  # the failure even when no talent was needed either way.
  # Two shapes, and the second is usually the honest one: `expect_reply:` says
  # what a pass has to contain, `never_reply:` says what a failure looks like.
  # A term taught last turn can come back understood in any number of sentences,
  # and only one of them mentions the place by name — asserting the words is
  # asserting a particular reply rather than the understanding behind it.
  def unmatched_reply(probe)
    said = stats[:last_reply].to_s
    out  = []
    want = probe[:expect_reply]
    nope = probe[:never_reply]
    out << "said #{said.truncate(120).inspect}, which doesn't match #{want.inspect}" if want && !want.match?(said)
    out << "said #{said.truncate(120).inspect}, which is #{nope.inspect}" if nope&.match?(said)
    out
  end

  # Did the thing actually happen? Talent choice is the cheap half of the
  # question. `effect:` runs after the call has been dispatched for real (see
  # execute_calls) and asks the database whether the chore is marked, the timer
  # is the length they asked for, the term is in the glossary.
  # A two-argument effect is handed what `baseline:` read BEFORE the turn, which
  # is what lets it count. "Took the recycling out twice" against a household
  # that already had one completion today is three, and a check for "at least
  # two" passes on one.
  def missed_effect(probe, user)
    check = probe[:effect]
    return [] if check.nil?
    return [] if check.arity == 1 ? check.call(user) : check.call(user, @baseline)

    ["nothing landed: #{probe[:effect_label] || "the effect check came back false"}"]
  end

  # The right talents in the wrong order, which for a deferred action is the whole
  # bug: the wait has to exist before the thing it's holding, and a turn that
  # calls them the other way round has already done the thing.
  def out_of_order(probe, named)
    wanted = Array(probe[:order]).select { |talent| named.include?(talent) }
    return [] if wanted.length < 2

    seen = named.select { |talent| wanted.include?(talent) }.uniq
    return [] if seen == wanted

    ["called #{seen.join(" then ")} — that order does it before the wait"]
  end

  # The right talent, twice. Two calls that each look right pass every other check
  # here: "remind me to call mom at 6" came back with one for tonight's six,
  # which had already gone, and one for tomorrow's.
  def repeated(probe, calls)
    return [] unless probe[:once]

    wanted = [probe[:talent], *Array(probe[:with])].compact
    # A refused call made nothing, so trying again after one is still once.
    named  = calls.reject { |c| c[:eval_refused] }.map { |c| c[:name].to_sym }
    named.tally.filter_map { |talent, n|
      "called #{talent} #{n} times — they asked for one" if n > 1 && wanted.include?(talent)
    }
  end

  # The right talent carrying the wrong arguments. `repeat` missing off a cycle,
  # `notify` missing off somebody else's reminder, and the reminder text that
  # was the person's request rather than the nudge, all read as a pass without
  # this.
  # `args` is met when ANY call to that talent carries all of it - "she took the
  # cans out, I did the trash" is two completions and only one is hers - and
  # `never_args` when NONE of them carries any of it.
  def bad_args(probe, calls)
    checks = [[probe[:args], false], [probe[:never_args], true]]
    checks.flat_map { |table, forbidden|
      (table || {}).flat_map { |talent, wanted|
        found  = calls.select { |c| c[:name].to_sym == talent.to_sym }
        landed = found.reject { |c| c[:eval_refused] }
        # A shape the talent refused never reached them, either way round.
        if landed.empty? && !forbidden && found.any?
          next ["#{talent} was refused: #{found.last[:eval_error].to_s.truncate(120)}"]
        end

        found = landed
        next [] if found.empty?

        misses = found.map { |call| arg_misses(talent, call, wanted, forbidden) }
        forbidden ? misses.flatten.uniq : (misses.find(&:empty?) || misses.first)
      }
    }
  end

  def arg_misses(talent, call, wanted, forbidden)
    # Read as the talent reads them: a pass-through talent's `args` object is
    # folded flat before it ever sees them.
    registered = Familiar::Talents[talent]
    sent = (call[:arguments] || {}).transform_keys(&:to_s)
    args = call[:arguments] || {}
    args = Familiar::Talents.normalize_function_arguments(registered, args) if registered
    # The timing comes off before a talent sees its arguments, and whether it was
    # there is exactly what a later-on probe asks.
    args = args.transform_keys(&:to_s).merge(sent.slice(*Familiar::Talents::TIMING_ARGS.map(&:to_s)))
    wanted.filter_map { |arg, want|
      got = args[arg.to_s]
      hit = (
        case want
        when Regexp then want.match?(got.to_s)
        when Proc then want.call(got.to_s)
        else got.to_s == want.to_s
        end
      )
      next if hit != forbidden

      "#{talent}(#{arg}: #{got.inspect})#{" — should not #{want.inspect}" if forbidden}" \
        "#{" — wanted #{want.inspect}" unless forbidden}"
    }
  end

  def probe_summary
    fails = stats[:probe_fail]
    unmet = stats[:probe_unmet]
    tried = stats[:probe_pass] + fails.length + unmet.length
    return "" if tried.zero? && stats[:probe_skipped].empty?

    [
      "\ntalent selection: #{stats[:probe_pass]}/#{tried} reached the right talent",
      fails.any? ? "\e[31m#{fails.map { |f| "  ✗ #{f}" }.join("\n")}\e[0m" : nil,
      unmet.any? ? "\e[33mnot answerable from this person's data:\n#{unmet.map { |u| "  ? #{u}" }.join("\n")}\e[0m" : nil,
      stats[:probe_skipped].any? ? "\e[90mnot offered: #{stats[:probe_skipped].join(", ")}\e[0m" : nil,
    ].compact.join("\n")
  end

  # Cheap mechanical checks for the tone rules that are actually checkable. The
  # judgement calls (warmth, not-a-receipt, fourth wall) still need human eyes.
  def warnings(reply, calls=[])
    out = []
    # The worst failure Familiar has, and the only one that is invisible from
    # outside: the words say it's done and nothing ran. The turn already buys
    # one corrective round for this (RETRY_NUDGE); reaching here means it took
    # the round and still didn't call anything.
    if calls.empty? && Familiar::Oracle::Turn.unbacked_claim(reply)
      out << "claims it did something, with no tool call behind it"
    end
    # The same, about one thing in particular, whatever else ran. The eval
    # never sees the corrective round and the correction the turn adds, so a
    # hit here is what a person would have been sent back a second time for.
    ran = calls.flat_map { |c| [c[:name].to_sym, c.dig(:arguments, "name").to_s.downcase.presence] }
    Familiar::Claims.unbacked(reply, ran: ran.compact.to_set).each { |hit|
      out << "says it did #{hit.claim.target} and didn't: #{hit.sentence.truncate(80).inspect}"
    }

    # No em-dash check: Familiar::Oracle::Turn.normalize_dashes takes them out on the
    # way to the person now, and `displayed` applies the same thing here. A flag
    # for something already corrected is noise in a report meant to be acted on.
    out << "stray marker left in output" if reply.match?(/\[\[/)
    out << "starts lowercase (forced-lowercase style)" if reply.match?(/\A[a-z]/)
    out << "mentions 'the context'" if reply.match?(/\bthe context\b/i)
    out << "claims to run something" if reply.match?(/let me (run|check the schema)/i)
    out << "code block in a Familiar reply" if reply.include?("```")
    out << "long (#{reply.length} chars)" if reply.length > 600
    out
  end

  def banner(title)
    "\n\e[1m#{title}\e[0m\n#{"=" * 60}"
  end

  def summary
    avg   = stats[:turns].zero? ? 0 : (stats[:elapsed] / stats[:turns])
    spend = stats[:cost_micros]
    money = Familiar::Oracle::Pricing.method(:format_micros)
    per   = stats[:turns].zero? ? 0 : spend / stats[:turns]
    [
      "\n#{"=" * 60}",
      "turns: #{stats[:turns]}  tool calls: #{stats[:tool_calls]}  " \
      "silent turns: #{stats[:no_talent]}  avg: #{avg.round(2)}s",
      persist? ? "spend: #{money.call(spend)} this run (#{money.call(per)}/turn) — `bx rails familiar:cost` for the running total" : "\e[90mnot persisted (FAMILIAR_EVAL_PERSIST=0)\e[0m",
      stats[:flags].any? ? "\e[33mflags: #{stats[:flags].tally.map { |f, n| "#{f} x#{n}" }.join(", ")}\e[0m" : "\e[32mno mechanical flags\e[0m",
      hand_over_spend,
    ].compact.join("\n")
  end

  # The eval is where nearly all local spend comes from, and it is billed to the
  # same account as everything else — so production's total was short by however
  # much of it happened. Sending it here rather than leaving a command to
  # remember: the run has just finished, the money has just been spent, and the
  # spool line for every call was written as the call happened.
  #
  # Never fatal. A sync that can't reach production leaves the file exactly where
  # it was and says so; the spend is not lost and the next run picks it up.
  def hand_over_spend
    return nil unless persist?

    waiting = Familiar::UsageSpool.pending
    return nil if waiting.empty?

    money = Familiar::Oracle::Pricing.method(:format_micros)
    total = waiting.sum { |row| row[:cost_micros].to_i }
    result = Familiar::UsageSync.call
    "handed #{result[:created]} calls (#{money.call(total)}) to production" \
      "#{" — #{result[:duplicate]} were already there" if result[:duplicate].to_i.positive?}"
  rescue StandardError => e
    "\e[33mspend not handed over (#{e.class}: #{e.message}) — " \
    "#{Familiar::UsageSpool.pending.length} calls still in the spool, `bx rails familiar:usage_sync` to retry\e[0m"
  end
end
