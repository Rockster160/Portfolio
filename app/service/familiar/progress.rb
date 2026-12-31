module Familiar
  # What the familiar says it's doing while a turn is still running.
  #
  # A turn can spend several rounds calling talents before a word of the reply
  # exists, and all of that used to sit behind a single "…". These are the
  # lines that go in its place — one per call, in the order they happen, so
  # the wait shows its work instead of just being long.
  #
  # Kept here rather than on each talent because it's presentation, not talent
  # semantics: the phrase is the difference between "print_again" and "asking
  # the printer", and only one of those belongs in front of a person. A talent
  # with no entry falls back to its own name in plain words, so a new one is
  # never blank — just less charming than it could be.
  module Progress
    module_function

    # Housekeeping the model does alongside the real work — jotting a fact down,
    # filing a stashed idea. A line reading "Adding a note" every time it kept
    # something is precisely the noise this is meant to replace, so these pass
    # without a word (see Familiar::SideEffects). Opening a talent never gets this
    # far: Turn answers it before the progress line.
    SILENT = Familiar::SideEffects::NAMES.to_set.freeze

    # `get_context` fronts two dozen unrelated sections, so naming it after any
    # one of them is wrong most of the time - "Checking your day" showed up
    # while setting up a doorbell lookout, which touches nothing about the day.
    #
    # Grouped rather than one line per section: a call asks for several at once
    # and they're usually all about the same thing, so the group is what the
    # person would call it. Several groups at once means the phrase for the
    # first, which is near enough and better than a list.
    CONTEXT_PHRASES = {
      "Checking your agenda"         => %i[today_agenda upcoming_agenda],
      "Going through your chores"    => %i[
        chores_pending_today
        chores_done_today
        chores_hot_picks
        chores_scheduled_today
        chores_overdue_backlog
        chores_all
      ],
      "Looking at what you logged"   => %i[recent_events],
      "Checking your lists"          => %i[lists],
      "Looking at your reminders"    => %i[upcoming_reminders active_lookouts running_timers],
      "Seeing what's waiting on you" => %i[pending_summonses pending_relays active_proposals],
      "Digging through your ideas"   => %i[stashed_ideas],
      "Looking through your spells"  => %i[attuned_spells sigils rituals invocation_shapes],
      "Checking on the house"        => %i[device_states],
      "Checking how things connect"  => %i[record_links],
      "Finding the right page"       => %i[app_pages],
      "Counting your pebbles"        => %i[pebble_balance],
    }.freeze

    # Reverse index, built once: section -> phrase.
    BY_SECTION = CONTEXT_PHRASES.each_with_object({}) { |(phrase, sections), h|
      sections.each { |s| h[s] = phrase }
    }.freeze

    PHRASES = {
      # Reading
      get_context:             "Looking things up",
      search_events:           "Digging through what you've logged",
      search_agenda:           "Searching your calendar",
      print_history:           "Looking up what you've printed",
      chore_progress:          "Pulling up how the week went",
      chore_history:           "Looking up who did it",
      check_weather:           "Checking the weather",
      list_reminders:          "Gathering your reminders",
      read_summons:            "Opening that up",
      view_image:              "Taking another look at that picture",
      read_attunement_guide:   "Working out what to watch for",

      # The printer
      print_again:             "Asking the printer",
      print_model:             "Getting the model",

      # Chores + events
      complete_chore:          "Marking that done",
      remove_chore_completion: "Unmarking that one",
      edit_chore_completion:   "Fixing that completion",
      create_chore:            "Setting up the chore",
      edit_chore:              "Adjusting the chore",
      log_event:               "Writing that down",
      edit_event:              "Correcting that entry",
      delete_event:            "Removing that entry",

      # Time
      set_timer:               "Starting the timer",
      cancel_timer:            "Stopping the timer",
      send_recipe_to_kitchen:  "Sending the recipe to the kitchen",
      schedule_reminder:       "Setting the reminder",
      move_reminder:           "Moving the reminder",
      cancel_reminder:         "Cancelling the reminder",
      remind_when:             "Setting up the lookout",
      alarm:                   "Setting the alarm",

      # Calendar + lists
      add_agenda_item:         "Putting it on your calendar",
      edit_agenda_item:        "Moving it on your calendar",
      add_list_item:           "Adding it to the list",
      edit_list_item:          "Editing the list",
      remove_list_item:        "Taking it off the list",
      show_builder:            "Checking Stock and Meals",
      add_builder_item:        "Adding it to the page",
      edit_builder_item:       "Updating the page",
      remove_builder_item:     "Taking it off the page",

      # Workouts
      show_workout_plan:       "Getting your workout plan",
      mark_workout_day:        "Marking that day done",

      # People
      message_partner:         "Passing it along",
      ping_device:             "Sending the ping",
      ask_partner:             "Asking them",
      ask_partner_choice:      "Asking them",
      ask_partner_multi:       "Asking them",
      relay_answer:            "Sending your answer back",
      ask_me:                  "Writing that up for you",

      # Ideas + summons
      stash_idea:              "Holding onto that",
      move_idea:               "Filing it somewhere else",
      defer_idea:              "Parking it for later",
      finish_idea:             "Ticking it off",
      drop_idea:               "Letting that go",
      answer_summons:          "Filling that in",
      skip_summons:            "Skipping it",

      # Automations
      cast_spell:              "Casting that spell",
      cast_sigil:              "Casting that spell",
      invoke_spell:            "Casting that spell",
      run_ritual:              "Running the ritual",
      save_ritual:             "Saving the ritual",
      forget_ritual:           "Forgetting the ritual",
      mac_command:             "Talking to the Mac",

      # Everything else
      withdraw_pebbles:        "Counting out your pebbles",
      set_font_size:           "Resizing the text",
      edit_briefing:           "Changing your briefing",
      dispel:                  "Putting that back",
    }.freeze

    # Nil means say nothing at all. Otherwise a talent with no entry falls back to
    # its own name in plain words: underscores out, first letter up, and nothing
    # else, because a guess that tries to be clever reads worse than a plain one
    # that's obviously mechanical.
    #
    # `args` is only consulted for the one talent whose subject lives in its
    # arguments rather than its name.
    def phrase_for(name, args=nil)
      key = name.to_s.to_sym
      return nil if SILENT.include?(key)
      return context_phrase(args) if key == :get_context

      PHRASES[key] || key.to_s.tr("_", " ").capitalize
    end

    def context_phrase(args)
      sections = Array(args.is_a?(Hash) ? (args[:sections] || args["sections"]) : nil)
      sections.filter_map { |s| BY_SECTION[s.to_s.to_sym] }.first || PHRASES[:get_context]
    end
  end
end
