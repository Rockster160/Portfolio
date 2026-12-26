# A calendar's sign-up link: anyone who opens it can make an account, or log in
# to theirs, and be on the calendar, then get the iPhone app. The same link the
# calendar's People page makes, copies and turns off (CalendarLinksController).
Familiar::Talents.register(
  name:        :calendar_signup_link,
  summary:     "Get the sign-up link for one of their calendars, which lets anyone who opens it " \
               "join the calendar and get the app; or make a new one, or turn it off.",
  description: <<~TXT,
    The sign-up link for one of their calendars. Anyone who opens it can make
    an account, or log in to theirs, and be on that calendar, able to add and
    change events, and is then shown where to get the iPhone app. Use it for
    "send me the sign-up link for the Painter Family calendar", "how do people
    join Ours?", "I need a link my family can use to get on the calendar".

    The link comes straight back to you in this same turn, so give it to them
    in the reply. A calendar with no link yet gets one made.

    `change` is "new" to replace the link with a new one, so the old one stops
    working ("someone shared the link who shouldn't have"), or "off" so nobody
    can join with it any more. Leave it out to just get the link.
  TXT
  feature:     :agenda,
  args:        {
    calendar: { type: :string, required: true, description: "Name of the calendar" },
    change:   { type: :string, required: false, description: "'new' for a new link in place of the old, 'off' to turn it off" },
  },
  level:       1,
  answers:     true,
  # Making or turning off the link is a write, so the eval only resolves it.
  acts:        true,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    change = payload[:change].to_s.strip.downcase.presence
    change = nil if change == "none"
    raise "change has to be new or off" unless [nil, "new", "off"].include?(change)

    agenda = ctx.resolve_writable_agenda(payload[:calendar], strict: true)
    raise "no calendar of theirs matches #{payload[:calendar].inspect}" if agenda.nil?
    unless AgendaMembers.manageable_by?(agenda, ctx.user)
      raise "only whoever owns #{agenda.name} can hand out its sign-up link"
    end

    summary = {
      nil   => "Sign-up link for #{agenda.name}",
      "new" => "New sign-up link for #{agenda.name}",
      "off" => "Turn off the sign-up link for #{agenda.name}",
    }[change]
    { summary: summary, resolved: { agenda_id: agenda.id, calendar_name: agenda.name, change: change } }
  },
  label:       ->(payload, _ctx) {
    title = payload[:change] == "off" ? "Sign-up link off" : "Sign-up link"
    { title: title, sub: payload[:calendar_name].to_s }
  },
  execute:     ->(payload, ctx) {
    agenda = Agenda.find(payload[:agenda_id])
    unless AgendaMembers.manageable_by?(agenda, ctx.user)
      raise "only whoever owns #{agenda.name} can change its sign-up link"
    end

    case payload[:change]
    when "off"
      agenda.join_link_off!
      next { calendar: agenda.name, link: nil, how: "The link is off now; nobody can join with it." }
    when "new"
      agenda.renew_join_token!
    else
      agenda.join_link!
    end

    url = Rails.application.routes.url_helpers.calendar_link_url(token: agenda.join_token)
    how = "Give them the link exactly as it is. Anyone who opens it joins #{agenda.name} " \
          "and can add and change events."
    how += " The old link no longer works." if payload[:change] == "new"
    { calendar: agenda.name, link: url, how: how }
  },
)
