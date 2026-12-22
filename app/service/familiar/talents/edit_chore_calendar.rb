Familiar::Talents.register(
  name:        :edit_chore_calendar,
  summary:     "Make one of their calendars the Household calendar that household chores show on, " \
               "or set the color chores show in on a calendar.",
  description: <<~TXT,
    Change how chores show on one of the user's own calendars. A chore set to
    show on the calendar is an all-day event on the day it's due: one assigned
    to someone goes on their own calendar, and an unassigned household chore
    on the Household calendar.

    `household` "true" makes this calendar the Household calendar ("put the
    household chores on Ours", "use the Tablet calendar for chores"), and
    "false" stops it being one, so household chores show on no calendar.

    `chore_color` is the color chore events take on this calendar ("make the
    chores green on the Tablet calendar"). Pass it as a hex color like
    "#22aa44", turning a color name into one, or "calendar" to put the chores
    back in the calendar's own color. With no color named, leave it out.

    Whether a chore shows on the calendar at all is set on the chore, with
    edit_chore.
  TXT
  feature:     :chores,
  args:        {
    calendar:    { type: :string, required: true,  description: "Name of one of their own calendars" },
    household:   { type: :string, required: false, description: "'true' to make it the Household calendar, 'false' to stop it being one" },
    chore_color: { type: :string, required: false, description: "Hex color like '#22aa44' for chores on this calendar, or 'calendar' for the calendar's own" },
  },
  confirm:     ->(payload, ctx) {
    household_flag = payload[:household].to_s.strip.presence
    # "none" is how a model fills a field it had nothing for, not a color.
    color = payload[:chore_color].to_s.strip.presence
    color = nil if color&.casecmp?("none")
    raise "nothing to change - say whether it's the Household calendar or what color chores take" if household_flag.nil? && color.nil?

    agenda = ctx.resolve_writable_agenda(payload[:calendar], strict: true)
    raise "no calendar of theirs matches #{payload[:calendar].inspect}" if agenda.nil?
    raise "#{agenda.name} belongs to someone else, so only they can change it" if agenda.user_id != ctx.user.id

    household = ctx.user.chore_household
    raise "they're in no household, so there are no household chores to place" if household_flag && household.nil?

    if color && !color.casecmp?("calendar") && !color.match?(/\A#\h{6}\z/)
      raise "chore_color has to be a hex color like #22aa44, or calendar"
    end

    resolved = { agenda_id: agenda.id, calendar_name: agenda.name }
    resolved[:household] = ::ActiveModel::Type::Boolean.new.cast(household_flag) if household_flag
    resolved[:chore_color] = color.downcase if color
    { summary: "Change chores on #{agenda.name}?", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    subs = []
    subs << (payload[:household] ? "Household calendar" : "not the Household calendar") unless payload[:household].nil?
    if payload[:chore_color] == "calendar"
      subs << "chores in the calendar's color"
    elsif payload[:chore_color].present?
      subs << "chores in #{payload[:chore_color]}"
    end
    { title: payload[:calendar_name].to_s, sub: subs.join(" · ").presence }
  },
  # Level 2: a pre-checked row that unticks back off, putting the Household
  # calendar and the chore color back as they were.
  level:       2,
  execute:     ->(payload, ctx) {
    agenda = ctx.user.agendas.find(payload[:agenda_id])
    unless payload[:household].nil?
      household = ctx.user.chore_household
      if payload[:household]
        household.update!(agenda: agenda)
      elsif household.agenda_id == agenda.id
        household.update!(agenda: nil)
      end
    end
    if payload[:chore_color].present?
      agenda.update!(chore_color: (payload[:chore_color] unless payload[:chore_color] == "calendar"))
    end
    { agenda_id: agenda.id }
  },
  receipt:     ->(result, _ctx) {
    "Updated chores on #{Agenda.find_by(id: result[:agenda_id])&.name || "the calendar"} ✓"
  },
)
