Familiar::Talents.register(
  name:        :log_event,
  summary:     "Log something that happened - a drink, meal, workout, feeling, check-in. A " \
               "household chore is complete_chore.",
  always:      true,
  description: <<~TXT,
    Log an ActionEvent - meals, drinks, workouts, water intake, feelings,
    check-ins, whatever the user wants tracked. `name` is what happened
    (short label). `notes` are optional. Use `count=N` when the same
    thing repeats (e.g. 5 glasses of water, 20 push-ups).

    ONLY for something that ALREADY HAPPENED. A log is a record of the past,
    and a plan is not one: "I'm about to have lunch", "I'm planning on sitting
    down to eat", "I'll grab a coffee after this" are all things that have not
    occurred, and writing them down as though they had puts a fact in their
    history that isn't true. React warmly and log nothing; if they want it
    held, that's the agenda. The moment they say they DID it, log it then.

    A state they've come into has already happened, and it's logged the
    moment they say so: "I'm sick", "I think I'm coming down with
    something", "I need you to keep track of my symptoms" all log "Sick".
    Automations are attuned to these, so sympathy without the log means nothing
    starts tracking. Say sorry AND log it.

    `at` is for when it happened earlier than now - "I got sick yesterday
    morning", "had a coffee at 8". Leave it out for something happening now.

    `data` holds the event's own measurements, by name, when they gave them:
    a workout read off a screenshot is `{ "Calories": 1394, "Duration": 146 }`,
    with Duration in minutes. Numbers that go in `data` stay out of `notes`.

    Something eaten is `name: "Food"` and something drunk is `name: "Drink"`,
    with what it was in `notes` and its Calories in `data` when they said them.
    Automations are attuned to those names, so a meal logged under its own
    name ("Chicken pot pie") is never counted. Each item they list is its own
    log: a shake and a pot pie are a Drink noted "Protein shake" and a Food
    noted "Chicken pot pie".

    A question about something already logged ("where are you logging
    this?", "did that go in?") is answered, not logged again. The card's
    rows that already ran are the record, and logging it a second time
    makes two of something they had once.
  TXT
  feature:     :events,
  args:        {
    name:  { type: :string, required: true,  description: "Short event label (e.g. 'Food', 'Workout')" },
    notes: { type: :string, required: false, description: "Optional free-form notes" },
    at:    { type: :iso_time, required: false, description: "When it happened (ISO), if earlier than now" },
    data:  { type: :object, required: false, description: "Measurements by name, e.g. Calories, Duration (minutes)" },
  },
  # `at` is a Time straight from the model and an ISO string once the proposal
  # has been stored and run from there, so both read it through resolve_time.
  confirm:     ->(payload, ctx) {
    at = ctx.resolve_time(payload[:at]) if payload[:at].present?
    raise "that hasn't happened yet - a log is for something already done" if at&.future?

    { summary: "Log #{payload[:name]}?", resolved: {} }
  },
  label:       ->(payload, _ctx) {
    notes = payload[:notes].to_s
    { title: payload[:name].to_s, sub: (notes if notes.present? && notes.length < 60) }
  },
  # The notes are part of what makes two logs the same: two Food logs, one
  # noted "Pot pie" and one "Cookie", are two things eaten, and merging them
  # would keep the first and drop the other.
  merge_key:   ->(payload) {
    "log_event:#{payload[:name].to_s.downcase.strip}:#{payload[:notes].to_s.downcase.strip}"
  },
  merge_label: ->(payload, count) { "#{count}× #{payload[:name]}" },
  # Level 2: logs immediately as a pre-checked row; unchecking deletes the log.
  level:       2,
  execute:     ->(payload, ctx) {
    at = ctx.resolve_time(payload[:at]) if payload[:at].present?
    event = ActionEvent.create!(
      user:      ctx.user,
      name:      payload[:name],
      notes:     payload[:notes],
      timestamp: at || Time.current,
      data:      payload[:data].to_h.symbolize_keys.transform_values(&:to_s).merge(source: "familiar"),
    )
    # Same side effects as an in-app log: invoke :event (so lookouts +
    # automations react) and broadcast to open views. ActionEvent has no model
    # callback for this on purpose (backfills skip it), so we call it here.
    ActionEventNotifier.notify(ctx.user, event, :added, auth: :familiar, auth_id: ctx.user.id)
    { action_event_id: event.id }
  },
  receipt:     ->(result, _ctx) {
    event = ActionEvent.find_by(id: result[:action_event_id])
    "Logged #{event&.name || "event"} ✓"
  },
)
