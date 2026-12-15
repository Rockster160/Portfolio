module Familiar
  # Which parts of Familiar a given person actually has.
  #
  # Not everyone in the household uses the whole app. Somebody may have no
  # chores, no completions and no pebbles, and no business firing commands at
  # the owner's Mac. Left alone, their companion keeps reaching for all of it:
  # the talents are offered whether or not the data exists, and the Rules of the
  # House teach chore-matching to every pet regardless.
  #
  # So each talent declares a FEATURE, each feature owns some context sections,
  # and a person HOLDS a set of them (User#familiar_features). Not holding one
  # takes its talents out of the schema list the model is even shown, takes its
  # sections out of `get_context`, and refuses the talent at execution time if
  # something slips past both.
  #
  # An ALLOW-list, deliberately. A feature added next month is off for everyone
  # until it's granted, so the failure mode is "she can't do the new thing yet"
  # rather than "she could do the new thing before anyone considered whether she
  # should". New PEOPLE are the other half of that trade and are handled
  # separately: User hands them DEFAULT at creation, so fail-closed on features
  # doesn't also mean a new account arrives inert.
  module Features
    module_function

    # Never grantable because it's never withheld. Timers, lore, reminders,
    # dispel, the stash, rituals, the weather - the things that make a companion
    # a companion rather than a front-end for one subsystem. Withholding these
    # would leave something that can't hold a conversation.
    CORE = :core

    # feature => context sections Familiar::Context.build produces for it.
    # Anything not listed here belongs to CORE and always ships.
    SECTIONS = {
      chores:     %i[
        chores_due_today
        chores_pending_today
        chores_done_today
        chores_hot_picks
        chores_scheduled_today
        chores_overdue_backlog
        chores_all
        pebble_balance
      ],
      agenda:     %i[today_agenda upcoming_agenda today_notable upcoming_notable],
      lists:      %i[lists],
      events:     %i[recent_events],
      arcana:     %i[attuned_spells sigils invocation_shapes],
      relay:      %i[pending_relays],
      summons:    %i[pending_summonses],
      mac:        [],
      # No sections of its own: the delivery list is a lookup, not something
      # worth carrying in every prompt.
      deliveries: [],
      # Same: eighty-odd boxes and items is a page of prompt to answer a
      # question nobody asks most days, and `search_inventory` reaches all of
      # it in one call when they do.
      inventory:  [],
      job_search: %i[job_search],
      # No section of its own. A position in every prompt is a fact that goes
      # stale between one message and the next, and `check_location` reaches
      # the live one in a single call when it actually matters.
      location:   [],
      # No section either: mail is searched when a question needs it, never
      # carried in the prompt.
      email:      [],
      # Nothing to carry: a label is asked for by name when it's wanted.
      labels:     [],
    }.freeze

    # The owner's alone, and ENFORCED rather than merely withheld: `enabled_for`
    # subtracts these from anybody else, so a stray grant - a script, a console,
    # a hand-edited array - cannot switch one on for the wrong person. Being
    # out of DEFAULT only ever meant "not handed over at signup", which is a
    # different and much weaker promise than the comments here were making.
    #
    # `mac` runs commands on the owner's machine. `deliveries` reads the
    # OWNER's cache (see Familiar::Deliveries) and there is no per-user one, so a
    # second holder would be looking at his packages. `job_search` is his job
    # hunt: whether he's interviewing, where, and how each one went. The board
    # itself is per-user and leaks nothing, but "only I have access to it" is
    # the requirement, and an allow-list that anything can add to isn't that.
    # `location` is here for the same reason as `deliveries`: LocationCache is
    # User.me's and there is no per-user one, so a second holder would be
    # reading the owner's position rather than their own. ScheduleCondition
    # refuses it a second time at fire time - a location check is reachable
    # from talents that are NOT gated on this one. `labels` prints on the
    # owner's label printer, the same as the admin-only QR label page.
    OWNER_ONLY = %i[mac deliveries job_search location labels].freeze

    # What a new account is handed.
    DEFAULT = (SECTIONS.keys - OWNER_ONLY).freeze

    # What to call each one when telling the model (or a person) what's off.
    LABELS = {
      chores:     "chores, completions, and pebbles",
      agenda:     "the calendar and agenda",
      lists:      "lists",
      events:     "logged events",
      arcana:     "Arcana spells",
      relay:      "passing messages to other people in the household",
      summons:    "the app's summons and surveys",
      mac:        "commands on the Mac",
      deliveries: "packages on their way",
      inventory:  "the inventory of boxes and where things are stored",
      job_search: "their job applications and the mail about them",
      location:   "where they are right now",
      email:      "their email inbox",
      labels:     "printing QR labels on their label printer",
    }.freeze

    def all
      SECTIONS.keys
    end

    def label_for(feature)
      LABELS[feature.to_sym] || feature.to_s
    end

    # Features this person holds. A nil user (the eval harness, and a couple of
    # background callers that build a prompt without one) is ungated rather than
    # empty: a system caller isn't a person to restrict, and treating it as one
    # would quietly strip every talent off the eval harness.
    def enabled_for(user)
      return all unless user.respond_to?(:familiar_features)

      held = Array(user.familiar_features).map { |f| f.to_s.to_sym } & all
      owner?(user) ? held : held - OWNER_ONLY
    end

    # Gated here rather than in `enabled?` so every reader agrees: the talent
    # list, `missing_for`, `hidden_sections` and the get_context enum all run
    # off this one answer, and a gate applied further down would have left them
    # describing a feature the person can't actually use.
    def owner?(user)
      user.respond_to?(:me?) && user.me?
    end

    def enabled?(user, feature)
      return true if feature.nil? || feature.to_sym == CORE

      enabled_for(user).include?(feature.to_sym)
    end

    # Features this person doesn't have, for saying so out loud.
    def missing_for(user)
      all - enabled_for(user)
    end

    # A talent is available when the person holds the feature it belongs to.
    def allows_talent?(user, talent)
      return true if talent.nil?

      enabled?(user, talent[:feature])
    end

    # A core talent can still carry options that reach into a feature — see
    # remind_when's `chore` condition. Returns the offending [arg, feature] pair,
    # or nil when the payload is fine, which is nearly always.
    def gated_arg(user, talent, payload)
      gates = talent[:gated_values]
      return nil if gates.blank? || payload.blank?

      gates.each { |arg, values|
        feature = values[payload[arg].to_s.to_sym]
        return [arg, feature] if feature && !enabled?(user, feature)
      }
      nil
    end

    def allows_payload?(user, talent, payload)
      gated_arg(user, talent, payload).nil?
    end

    # Context sections to drop for this person. Empty for most people, so the
    # common path is one array subtraction.
    def hidden_sections(user)
      missing_for(user).flat_map { |feature| SECTIONS[feature] || [] }
    end
  end
end
