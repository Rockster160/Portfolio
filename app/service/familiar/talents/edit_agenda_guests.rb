# The guest list on an event: their contacts and anyone else by name, each marked invited,
# confirmed, tentative or declined, or taken off.
#
# Nothing here reaches the people on it. The list is for their own reference -
# who's coming, who hasn't answered - and nothing reads it to send anything.
Familiar::Talents.register(
  name:        :edit_agenda_guests,
  summary:     "Put people on an event's guest list, mark them confirmed, tentative, declined or just " \
               "invited, or take them off. A list for their own reference - nobody is invited or told.",
  description: <<~TXT,
    Keep the guest list on something already on their calendar: "add Carlos
    and Priya to Saturday's party", "Dana said she's coming to game night",
    "Whit might make it to the BBQ", "Sam can't come anymore", "take Jo off
    the dinner list".

    It's a list for their own reference and nothing else. Nobody on it is
    sent an invite, a text or an email, and none of it reaches Google - so
    never say anyone was invited or notified. Say they're on the list.

    `item` is the event by its title, as they said it. `names` is the people,
    comma separated, as they named them. They don't have to be contacts:
    anyone who isn't goes on the list by name.
    `status` is where those people stand now: `invited` (the default, on the
    list without an answer yet), `confirmed` ("she's coming", "he said yes"),
    `tentative` ("maybe", "might make it"), `declined` ("can't come", "said
    no"). `remove` takes them off the list entirely - for someone who was
    never coming, not for a no, which is `declined`.

    One call sets every person named to the same status. For people at
    different statuses, call once per status.
  TXT
  feature:     :agenda,
  args:        {
    item:      { type: :string, required: true,  description: "The event's title as they said it" },
    hint_date: { type: :string, required: false, description: "YYYY-MM-DD, only to tell two events with the same name apart" },
    names:     { type: :string, required: true,  description: "The people, comma separated, as they named them" },
    status:    {
      type:        :enum,
      required:    false,
      default:     :invited,
      values:      %i[invited confirmed tentative declined remove],
      description: "Where those people stand now, or `remove` to take them off the list",
    },
  },
  # Changes nothing but their own list, and a dispel puts it back.
  level:       2,
  confirm:     ->(payload, ctx) {
    item = ctx.resolve_agenda_item(payload[:item], hint_date: payload[:hint_date])
    raise "no event matching #{payload[:item].inspect} on a calendar they can edit" if item.nil?

    names = payload[:names].to_s.split(/,|\band\b|&/i).map(&:squish).compact_blank
    raise "no names to put on the guest list" if names.empty?

    book    = AddressBook.new(ctx.user)
    found   = names.index_with { |name| book.match_contact(name) }
    people  = found.values.compact.uniq
    typed   = item.phantom? ? [] : item.guests.where(contact_id: nil).pluck(:name)
    # Someone on the list by name is known by their first name too, when only one has it.
    others  = found.select { |_name, contact| contact.nil? }.keys.map { |name|
      same = typed.select { |on_list| on_list.downcase.start_with?("#{name.downcase} ") }
      typed.none? { |on_list| on_list.casecmp?(name) } && same.one? ? same.first : name
    }.uniq

    status = (payload[:status].presence || :invited).to_s
    if status == "remove"
      others = others.select { |name| typed.any? { |on_list| on_list.casecmp?(name) } }
      raise "nobody by that name is on the guest list for #{item.name}" if people.empty? && others.empty?
    end
    who = (people.map(&:name) + others).to_sentence
    summary = (
      if status == "remove"
        "Take #{who} off the guest list for #{item.name}?"
      else
        "Mark #{who} #{status} for #{item.name}?"
      end
    )

    resolved = {
      occurrence_id: item.display_id,
      event:         item.name,
      contact_ids:   people.map(&:id),
      others:        others.presence,
      status:        status,
    }.compact
    { summary: summary, resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    status = (payload[:status].presence || :invited).to_s
    { title: "🎟️ #{payload[:names]}", sub: "#{status == "remove" ? "off the list" : status} · #{payload[:event] || payload[:item]}" }
  },
  execute:     ->(payload, ctx) {
    item = AgendaItem.locate_for_user(payload[:occurrence_id], ctx.user, editable: true)
    raise "#{payload[:event] || "That event"} isn't on a calendar they can edit anymore" if item.nil?

    people = ctx.user.contacts.where(id: payload[:contact_ids]).to_a + Array(payload[:others])
    item = (
      if payload[:status].to_s == "remove"
        item.remove_guests!(people)
      else
        item.set_guests!(people, status: payload[:status].presence || :invited)
      end
    )

    {
      event:   item.name,
      status:  payload[:status],
      changed: people.map { |person| person.is_a?(Contact) ? person.name : person },
      guests:  item.guest_list.map { |guest| "#{guest[:name]} (#{guest[:status]})" },
    }
  },
  receipt:     ->(result, _ctx) {
    who = result[:changed].to_sentence
    if result[:status].to_s == "remove"
      "Took #{who} off the guest list for **#{result[:event]}** ✓"
    else
      "#{who} #{result[:changed].one? ? "is" : "are"} #{result[:status]} for **#{result[:event]}** ✓"
    end
  },
)
