Familiar::Talents.register(
  name:        :edit_chore,
  summary:     "Mark a chore DUE - still to do (\"mark X as due\", \"we need to do X today\"/" \
               "\"tomorrow\") - or change one: rename, schedule, assignee, urgency, a bump until " \
               "it's done, groups, notes, daily count, showing it on the calendar, archive.",
  description: <<~TXT,
    Edit an existing chore. Use to rename, change the schedule, reassign, set
    when it's next due, change how urgent it is, or archive/unarchive a chore
    the user already has. Only include the fields that are changing.

    `priority` is urgency, not payout — it sorts the chore up the Today list,
    weights its odds of being picked as a Hot Pick, and flags the card when
    it's critical or high. It is the chore's standing level: "make the litter
    box high priority", "stop pushing the litter box at me". The pebble
    reward is a separate thing; don't reach for one when they meant the other.

    `bump_priority` raises it for NOW, until it's next done, and then it falls
    back to its own level by itself: "bump Trim Fae Nails to high", "that
    one's urgent until it's done", "push the vet thing up for now". A bump
    with no level named is "high". "none" takes a bump off.

    `escalate_after_days` with `escalate_to` makes it rise by itself once it
    has been waiting that many days, and drop back when it's done: "if the
    gutters sit for a week, make them high". 0 takes the rule off.

    `skip_if_done_within_days` lets a scheduled day go when the chore was done
    that many days before it: "if I got the mail the day before, don't put it
    up on Tuesday" is 1. 0 takes the rule off.

    `due` vs `schedule` — these are different things and mixing them up is the
    easy mistake. `schedule` is the RECURRENCE, how often it comes back ("every
    Sunday", "weekdays"). `due` is a ONE-OFF date for the next time only, and
    it leaves the recurrence alone: "the trash goes out Tuesday this week",
    "bump the vet thing to Friday", "this one's due tomorrow", "we need to trim
    Fae's claws tomorrow". "Mark X as due" with no day is `due: "today"`, the
    same as the Mark Due button. An existing chore said with a day
    is this, never a new chore and never a schedule change. Pass "today",
    "tomorrow" or a weekday as the WORD - after midnight "tomorrow" is the day
    they wake up into, and the word is counted that way - a YYYY-MM-DD for a
    date they named, or a full ISO datetime when the hour genuinely matters.
    Pass "none" to clear it.

    `notes` REPLACES the chore's notes. To add to them, include what's there.

    `times_a_day` is how many times a day it's done before it counts as
    done - "make it 5 a day" is `times_a_day: 5`, and 1 puts it back to once.

    `show_on_agenda` "true" puts the chore on the calendar as an all-day event
    on the day it's next due, and "false" takes it off: "put the litter box on
    the calendar", "stop showing the gutters on our calendar". Moving it to
    another day is `due`.

    `groups` REPLACES the groups the chore is filed under (comma-separated);
    a hearth shows the chores in the groups it watches. To add one, include
    the ones it already has. Pass "none" to clear them.
  TXT
  feature:     :chores,
  args:        {
    chore:                    { type: :string, required: true,  description: "Fuzzy name of the chore to edit" },
    name:                     { type: :string, required: false, description: "New name" },
    schedule:                 { type: :string, required: false, description: "New RECURRENCE, e.g. 'every Sunday', or 'none' to stop it repeating" },
    due:                      { type: :string, required: false, description: "When it's next due - 'today', 'tomorrow', a weekday, YYYY-MM-DD, ISO datetime, or 'none'. A one-off, not the recurrence" },
    assignee:                 { type: :string, required: false, description: "New assignee (household member first name)" },
    priority:                 { type: :string, required: false, description: "New urgency: critical, high, normal, low, or none" },
    disabled:                 { type: :string, required: false, description: "'true' to archive, 'false' to unarchive" },
    show_on_agenda:           { type: :string, required: false, description: "'true' to show it on the calendar on the day it's due, 'false' to take it off" },
    groups:                   { type: :string, required: false, description: "The FULL comma-separated list of groups, or 'none'" },
    notes:                    { type: :string, required: false, description: "The chore's notes in full, or 'none' to clear" },
    times_a_day:              { type: :integer, required: false, description: "Times a day it's done before it counts as done (1-99)" },
    bump_priority:            {
      type:        :string,
      required:    false,
      description: "Urgency for now, held until it's next done: critical, high, normal, low, or none to take it off",
    },
    escalate_after_days:      {
      type:        :integer,
      required:    false,
      description: "Days it can wait before rising to escalate_to - 0 takes the rule off",
    },
    escalate_to:              {
      type:        :string,
      required:    false,
      description: "The urgency it rises to: critical, high, normal, or low",
    },
    skip_if_done_within_days: {
      type:        :integer,
      required:    false,
      description: "Let a scheduled day go when it was done this many days before - 0 takes the rule off",
    },
  },
  confirm:     ->(payload, ctx) {
    chore = ctx.resolve_chore(payload[:chore])
    ctx.no_chore!(payload[:chore]) if chore.nil?

    # An edit with nothing to edit is a mistake worth catching here, the same
    # way update_delivery catches it. Left through, `execute` writes no
    # attributes, returns `updated_fields: []` and `before: {}`, and the receipt
    # still says "Updated Charge Villager Car ✓" over a dispel row that dispels
    # nothing (prod conversation_action 493). A phantom confirmation is worse than an
    # error, because the error is the thing that makes the model say what it
    # actually wants changed.
    given = payload.values_at(
      :name, :schedule, :due, :assignee, :priority, :disabled, :groups, :notes, :times_a_day,
      :bump_priority, :escalate_after_days, :escalate_to, :skip_if_done_within_days,
      :show_on_agenda,
    )
    if given.all? { |v| v.to_s.strip.blank? }
      raise "nothing to change on #{chore.name} - say what should be different"
    end
    times = payload[:times_a_day]
    raise "times_a_day has to be 1 to 99" if times.present? && !times.to_i.between?(1, 99)

    assignee_id = payload[:assignee].present? ? ctx.resolve_household_user(payload[:assignee])&.id : nil
    # Parse the schedule to the real recurrence hash here (the old code assigned
    # a nonexistent `schedule_text=`, silently dropping every schedule edit).
    recurrence = Familiar::ChoreScheduleParser.parse(payload[:schedule], on: ctx.user.perceived_today) if payload[:schedule].present?
    # Both come back from the parser as nil, and only one of them is an edit:
    # left alone, either reads back as done while the chore keeps repeating.
    stop_repeating = Familiar::ChoreScheduleParser.one_off?(payload[:schedule])
    if payload[:schedule].present? && recurrence.nil? && !stop_repeating
      raise "couldn't read #{payload[:schedule].inspect} as a schedule"
    end

    # Resolved here rather than at execute so an unparseable date is caught
    # while the model can still say so, instead of silently not moving anything.
    due = ctx.resolve_due(payload[:due]) if payload[:due].present?
    raise "couldn't read #{payload[:due].inspect} as a due date" if payload[:due].present? && due.nil?

    # Same reason as the due date: resolved now so an unrecognized word
    # comes back as an error the model can act on, rather than an edit
    # that silently leaves the priority where it was.
    priority = Chore.priority_key(payload[:priority]) if payload[:priority].present?
    if payload[:priority].present? && priority.nil?
      raise "unknown priority #{payload[:priority].inspect} — use critical, high, normal, low, or none"
    end

    bump = payload[:bump_priority].to_s.strip.presence
    if bump
      bump = Chore.clears_bump?(bump) ? "clear" : Chore.priority_key(bump)
      raise "unknown bump #{payload[:bump_priority].inspect} — use critical, high, normal, low, or none" if bump.nil?
    end

    escalation = Familiar::ChoreRules.escalation(payload, chore)
    skip_days = Familiar::ChoreRules.days(payload[:skip_if_done_within_days], :skip_if_done_within_days)

    groups = payload[:groups].to_s.strip
    tags = (groups.casecmp?("none") ? [] : GroupTaggable.normalize(groups)) if groups.present?

    {
      summary:  "Edit #{chore.name}?",
      resolved: {
        chore_id:       chore.id,
        assignee_id:    assignee_id,
        recurrence:     recurrence,
        # A single task from here on: no schedule, and it archives once done.
        stop_repeating: (true if stop_repeating),
        priority:       priority,
        # "clear" is the unset-it sentinel; an absent key means "leave it".
        due_at_iso:     (due == :clear ? "clear" : due&.iso8601),
        # nil leaves the groups alone; [] is "none".
        tags:           tags,
        # "clear" takes a bump off; nil leaves it alone.
        bump:           bump,
        escalation:     escalation,
        # 0 is "no rule"; nil leaves it alone.
        skip_days:      skip_days,
      },
    }
  },
  label:       ->(payload, ctx) {
    chore = Chore.find_by(id: payload[:chore_id])
    base = chore&.name || payload[:chore].to_s
    diffs = []
    diffs << "name → #{payload[:name]}" if payload[:name].present?
    diffs << "schedule → #{payload[:schedule]}" if payload[:schedule].present?
    if payload[:due_at_iso] == "clear"
      diffs << "no due date"
    elsif payload[:due_at_iso].present?
      diffs << "due #{ctx.friendly_due(Time.zone.parse(payload[:due_at_iso].to_s))}"
    end
    diffs << "priority → #{payload[:priority]}" if payload[:priority].present?
    diffs << "groups → #{Array(payload[:tags]).join(", ").presence || "none"}" unless payload[:tags].nil?
    diffs << "assign → #{User.find_by(id: payload[:assignee_id])&.first_name}" if payload[:assignee_id]
    diffs << "notes → #{payload[:notes].to_s.first(30)}" if payload[:notes].present?
    diffs << "#{payload[:times_a_day]}× a day" if payload[:times_a_day].present?
    diffs.concat(Familiar::ChoreRules.label_lines(payload))
    diffs << (payload[:disabled] == "true" ? "archive" : "unarchive") if payload.key?(:disabled)
    if payload[:show_on_agenda].present?
      diffs << (payload[:show_on_agenda].to_s == "true" ? "on the calendar" : "off the calendar")
    end
    { title: base, sub: diffs.join("\n").presence }
  },
  # Level 2: the edit lands as a pre-checked row that unticks back off, putting
  # back every column it wrote.
  level:       2,
  execute:     ->(payload, _ctx) {
    chore = Chore.find(payload[:chore_id])
    attrs = {}
    attrs[:name]                = payload[:name]        if payload[:name].present?
    attrs[:assigned_to_user_id] = payload[:assignee_id] if payload[:assignee_id]
    attrs[:recurrence]          = payload[:recurrence]  if payload[:recurrence].present?
    attrs.merge!(recurrence: {}, one_off: true) if payload[:stop_repeating]
    attrs[:priority]            = payload[:priority]    if payload[:priority].present?
    attrs[:tags]                = Array(payload[:tags]) unless payload[:tags].nil?
    attrs[:target_count]        = payload[:times_a_day] if payload[:times_a_day].present?
    if payload[:notes].present?
      attrs[:notes] = (payload[:notes] unless payload[:notes].to_s.strip.casecmp?("none"))
    end
    if payload[:due_at_iso].present?
      attrs[:marked_due_at] = (Time.zone.parse(payload[:due_at_iso].to_s) unless payload[:due_at_iso] == "clear")
    end
    if payload.key?(:disabled)
      attrs[:archived_at] = payload[:disabled] == "true" ? Time.current : nil
    end
    if payload[:show_on_agenda].present?
      attrs[:show_on_agenda] = payload[:show_on_agenda].to_s == "true"
    end
    attrs.merge!(Familiar::ChoreRules.attrs(payload))
    chore.update!(attrs) unless attrs.empty?
    {
      chore_id:       chore.id,
      updated_fields: attrs.keys,
    }
  },
  receipt:     ->(_result, ctx) {
    name = Chore.find_by(id: ctx.proposal["payload"]&.dig("chore_id"))&.name || "chore"
    "Updated #{name} ✓"
  },
)
