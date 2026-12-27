# Asking people to an event, or taking the ask back. Each person asked gets a
# notification and answers from it, whether or not they're on its calendar
# (AgendaItem#invite!).
Familiar::Talents.register(
  name:        :invite_to_event,
  summary:     "Invite people to an event on their calendar, so each gets a notification and can say " \
               "whether they're going; or take an invite back.",
  description: <<~TXT,
    Ask people to something already on their calendar: "invite Mara to the
    family party", "ask Mum and Dad to Sunday dinner", "send Jo an invite for
    the hike", "uninvite Sam from game night".

    Each person asked gets a notification, sees the event on their own
    calendar and answers going, maybe or can't go. They don't have to be on
    the calendar it's on. They do have to have an account here: someone they
    share a calendar with, a contact linked to an account, or anyone by their
    exact username or email.

    `item` is the event by its title. `names` is the people, comma separated,
    as they named them. `remove` is "true" to take the invite back.

    One date of a repeating event is asked about on its own. Someone who has
    no account here comes back named as missing, and nobody is asked in their
    place.
  TXT
  feature:     :agenda,
  args:        {
    item:      { type: :string, required: true,  description: "The event's title as they said it" },
    hint_date: { type: :string, required: false, description: "YYYY-MM-DD, only to tell two events with the same name apart" },
    names:     { type: :string, required: true,  description: "The people, comma separated, as they named them" },
    remove:    { type: :string, required: false, description: "'true' to take their invite back" },
  },
  # Reaches other people, so it waits for a yes.
  level:       3,
  confirm:     ->(payload, ctx) {
    item = ctx.resolve_agenda_item(payload[:item], hint_date: payload[:hint_date])
    raise "no event matching #{payload[:item].inspect} on a calendar they can edit" if item.nil?
    raise "#{item.name} isn't an event, so nobody can be invited to it" unless item.event?
    raise "#{item.name} is on Google Calendar, which does its own inviting" if item.agenda.managed_externally?

    names = payload[:names].to_s.split(/,|\band\b|&/i).map(&:squish).compact_blank
    raise "no names to invite" if names.empty?

    found   = names.index_with { |name| Familiar::EventPeople.find(ctx.user, name) }
    missing = found.select { |_name, person| person.nil? }.keys
    people  = found.values.compact.uniq
    raise "#{missing.to_sentence} #{missing.one? ? "doesn't" : "don't"} have an account here" if people.empty?

    who    = people.map { |person| PersonNames.for(person, viewer: ctx.user) }
    remove = payload[:remove].to_s == "true"
    {
      summary:  remove ? "Uninvite #{who.to_sentence} from #{item.name}?" : "Invite #{who.to_sentence} to #{item.name}?",
      resolved: {
        occurrence_id: item.display_id,
        event:         item.name,
        user_ids:      people.map(&:id),
        who:           who,
        missing:       missing.presence,
        remove:        remove.to_s,
      }.compact,
    }
  },
  label:       ->(payload, _ctx) {
    who = Array(payload[:who]).to_sentence.presence || payload[:names].to_s
    { title: "✉️ #{who}", sub: "#{payload[:remove] == "true" ? "uninvite" : "invite"} · #{payload[:event] || payload[:item]}" }
  },
  execute:     ->(payload, ctx) {
    item = AgendaItem.locate_for_user(payload[:occurrence_id], ctx.user, editable: true)
    raise "#{payload[:event] || "That event"} isn't on a calendar they can edit anymore" if item.nil?

    people = User.where(id: payload[:user_ids]).to_a
    remove = payload[:remove].to_s == "true"
    item   = remove ? item.uninvite!(people) : item.invite!(people, by: ctx.user)
    {
      event:      item.name,
      removed:    remove,
      changed:    people.map { |person| PersonNames.for(person, viewer: ctx.user) },
      no_account: payload[:missing],
    }.compact
  },
  receipt:     ->(result, _ctx) {
    who  = result[:changed].to_sentence
    line = result[:removed] ? "Uninvited #{who} from **#{result[:event]}** ✓" : "Invited #{who} to **#{result[:event]}** ✓"
    missing = result[:no_account]
    next line if missing.blank?

    "#{line}\n#{missing.to_sentence} #{missing.one? ? "doesn't" : "don't"} have an account here."
  },
)
