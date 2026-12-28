Familiar::Talents.register(
  name:        :edit_event,
  summary:     "Change a logged event's name, notes, time or measurements - a meal's items and calories.",
  description: <<~TXT,
    Edit a recently-logged event - change name, notes, timestamp or its
    measurements. Pass a specific `id` (e.g. from search_events), or `event`
    as a fuzzy name with `when` to narrow it. Only include the fields that are
    changing.

    `data` sets measurements by name, over what the event has: a key given
    replaces that key, and the rest stay. A logged meal keeps `Items`, each
    thing eaten with its calories (`{"Salmon": 300, "Rice Pilaf ⅓": 250}`), and
    `Calories`, their total. A correction to what was eaten sends the whole new
    `Items` in that shape, with `notes` to match; `Calories` is worked out from
    the items when it is left out.
  TXT
  feature:     :events,
  args:        {
    id:    { type: :integer,  required: false, description: "Exact ActionEvent id (e.g. from search_events)" },
    event: { type: :string,   required: false, description: "Fuzzy name of the event to edit (if no id)" },
    when:  { type: :string,   required: false, default: "last", description: "One of: today, yesterday, this morning, last" },
    name:  { type: :string,   required: false, description: "New event name" },
    notes: { type: :string,   required: false, description: "New notes" },
    at:    { type: :iso_time, required: false, description: "New timestamp (ISO)" },
    data:  { type: :object,   required: false, description: "Measurements to set by name, e.g. Calories, or a meal's whole Items" },
  },
  confirm:     ->(payload, ctx) {
    event = payload[:id].present? ? ctx.user.action_events.find_by(id: payload[:id]) : ctx.resolve_event(payload[:event], hint: payload[:when] || "last")
    raise "no event matching #{(payload[:id] || payload[:event]).inspect}" if event.nil?

    { summary: "Edit #{event.name}?", resolved: { action_event_id: event.id } }
  },
  # A meal's calories are on their Meals page. See Familiar::MealLookup.
  guard:       ->(payload, ctx) { Familiar::MealLookup.check!(payload, ctx) },
  label:       ->(payload, ctx) {
    event = ActionEvent.find_by(id: payload[:action_event_id])
    base = event&.name || payload[:event].to_s
    diffs = []
    diffs << "name → #{payload[:name]}" if payload[:name].present?
    diffs << "notes → #{payload[:notes].to_s.first(30)}" if payload[:notes].present?
    diffs << "time → #{Familiar::Clock.at(ctx.resolve_time(payload[:at]))}" if payload[:at].present?
    if payload[:data].present?
      data  = Familiar::EventData.merge(event&.data, payload[:data])
      shown = payload[:data].to_h.keys.map(&:to_s) | (data.key?("Calories") ? ["Calories"] : [])
      diffs += shown.map { |key| "#{key} → #{Familiar::EventData.phrase(data[key])}" }
    end
    { title: base, sub: diffs.join("\n").presence }
  },
  execute:     ->(payload, ctx) {
    event = ActionEvent.find(payload[:action_event_id])
    attrs = {}
    attrs[:name]      = payload[:name]  if payload[:name].present?
    attrs[:notes]     = payload[:notes] if payload[:notes].present?
    attrs[:timestamp] = ctx.resolve_time(payload[:at]) if payload[:at].present?
    attrs[:data]      = Familiar::EventData.merge(event.data, payload[:data]) if payload[:data].present?
    if attrs.any? && event.update!(attrs)
      ActionEventNotifier.notify(ctx.user, event, :changed, auth: :familiar, auth_id: ctx.user.id)
    end
    { action_event_id: event.id }
  },
  receipt:     ->(result, _ctx) {
    event = ActionEvent.find_by(id: result[:action_event_id])
    "Updated #{event&.name || "event"} ✓"
  },
)
