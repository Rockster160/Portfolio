# When they hear about an event ahead of time: one event, a whole series, or
# the default every event follows (AgendaReminders).
Familiar::Talents.register(
  name:        :set_event_reminder,
  summary:     "Change how long before a calendar event, or before leaving for it, they get its " \
               "notifications, one or several, or turn them off - for one event, a repeating one, or as the " \
               "default for every event.",
  description: <<~TXT,
    Set how far ahead of a calendar event its own notification comes: "remind
    me an hour before the dentist", "don't notify me about standup", "always
    remind me 30 minutes before things on my calendar", "put the party back
    to the normal reminder".

    `item` is the event by its title. Leave it out to change their DEFAULT,
    which every event without a reminder of its own follows.

    `minutes` is whole minutes before the start, 0 being as it starts. Put
    "leave-" in front to count from when they have to leave instead, and
    "end-" from when it ends: "tell me when it's time to leave for the
    dentist" is "leave-0", and "10 minutes before I have to go" is "leave-10".
    For several, list them all with commas: "a day before and an hour before"
    is "1440, 60". What you give replaces what was set, unless `add` is "true",
    which keeps those too ("also remind me an hour before the dentist").
    "none" is no notification, and "default" puts an event back on their
    default. `series` is "true" for every date of a repeating event,
    when they said always or every.

    It belongs to them alone. Nobody else on the calendar is changed.
  TXT
  feature:     :agenda,
  args:        {
    item:      { type: :string, required: false, description: "The event's title as they said it; leave out to change the default for every event" },
    hint_date: { type: :string, required: false, description: "YYYY-MM-DD, only to tell two events with the same name apart" },
    minutes:   { type: :string, required: true,  description: "Minutes before the start, or before leaving as 'leave-10', several with commas ('1440, 60'), or 'none', or 'default'" },
    add:       { type: :string, required: false, description: "'true' to keep the reminders already set and add these" },
    series:    { type: :string, required: false, description: "'true' for every date of a repeating event" },
  },
  # A setting of their own, and a dispel puts it back.
  level:       2,
  confirm:     ->(payload, ctx) {
    said = payload[:minutes].to_s.strip.downcase
    minutes = said.in?(%w[none default]) ? [] : AgendaReminder.list(said.split(",").map(&:strip))
    if said.blank? || minutes.any? { |lead| AgendaReminder.split(lead).nil? }
      raise "minutes has to be whole numbers of minutes, with leave- or end- in front of one, or none or default"
    end

    adding = payload[:add].to_s == "true" && minutes.any?
    settle = ->(existing) {
      minutes = AgendaReminder.list(existing + minutes) if adding
      raise "that's further ahead than a reminder can go" if minutes.any? { |lead| AgendaReminder.split(lead).last > AgendaReminder::MAX_MINUTES }
      raise "#{AgendaReminder::MOST} reminders is the most there can be" if minutes.size > AgendaReminder::MOST

      said = minutes.join(", ") if minutes.any?
      said == "default" ? "the default" : AgendaReminder.words(minutes)
    }
    if payload[:item].blank?
      raise "the default can't be set to the default" if said == "default"

      words = settle.call(AgendaReminder.list(AgendaPreference.for(ctx.user).default_reminder_minutes))
      next { summary: "Remind you #{words} for every event?", resolved: { minutes: said, words: words } }
    end

    item = ctx.resolve_agenda_item(payload[:item], hint_date: payload[:hint_date], editable: false)
    raise "nothing on their calendar matches #{payload[:item].inspect}" if item.nil?

    series = payload[:series].to_s == "true" && item.agenda_schedule_id.present?
    words = settle.call(AgendaReminders.for(ctx.user, item).minutes)
    {
      summary:  "Set the reminder for #{item.name} to #{words}?",
      resolved: { occurrence_id: item.display_id, event: item.name, minutes: said, words: words, series: series.to_s },
    }
  },
  label:       ->(payload, _ctx) {
    { title: "🔔 #{payload[:event] || "Every event"}", sub: payload[:words].to_s }
  },
  execute:     ->(payload, ctx) {
    minutes = { "none" => [], "default" => :default }.fetch(payload[:minutes].to_s) { |said| said.split(",").map(&:strip) }
    if payload[:occurrence_id].blank?
      preference = AgendaPreference.for(ctx.user)
      preference.update!(default_reminder_minutes: minutes)
      preference.broadcast!
      next { words: payload[:words] }
    end

    item = AgendaItem.locate_for_user(payload[:occurrence_id], ctx.user)
    raise "#{payload[:event] || "That event"} isn't on their calendar anymore" if item.nil?

    AgendaReminder.set!(ctx.user, item, minutes: minutes, series: payload[:series].to_s == "true")
    { event: item.name, words: payload[:words] }
  },
  receipt:     ->(result, _ctx) { "Reminder for #{result[:event] ? "**#{result[:event]}**" : "every event"}: #{result[:words]} ✓" },
)
