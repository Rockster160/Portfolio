# The notes saved on their contacts, for several people at once: who's
# coming to dinner and what each of them can't eat.
#
# The people come either as names or as an event on their calendar: its guest
# list, and any contact named in its title and notes.
Familiar::Talents.register(
  name:        :contact_notes,
  summary:     "Read the notes saved on their contacts - allergies, dietary restrictions, " \
               "preferences - for one person, a list of people, or everyone named on an event.",
  description: <<~TXT,
    Read what's saved in the notes on their contacts: "does Carlos have any
    allergies?", "Dana, Whit and Priya are coming over, anything I should
    know food-wise?", "what should I watch out for at Saturday's party?".

    `names` is the people as they named them, separated by commas. `event` is
    an event on their calendar by its title, as they'd say it ("party",
    "Whit's birthday dinner"); everyone on its guest list is read, along with
    anyone named in its title and notes. Give either, or both.

    Every person comes back with their notes, or marked as not in their
    contacts, or as having no notes. Someone on the guest list also carries
    where they stand - confirmed, tentative, invited or declined - so leave
    out anyone who declined when working out what to cook for. Answer from
    what came back: say what to watch out for, what several of them share,
    and say plainly who you have nothing on - nothing saved is not the same
    as no allergies.
  TXT
  args:        {
    names: { type: :string, required: false, description: "The people, comma separated, as they named them" },
    event: { type: :string, required: false, description: "An event's title, to read the people on it" },
  },
  # A read of their own contacts. Nothing is written.
  auto:        true,
  answers:     true,
  confirm:     ->(payload, ctx) {
    names = payload[:names].to_s.split(/,|\band\b|&/i).map(&:squish).compact_blank
    event = payload[:event].to_s.strip.presence
    raise "no names or event to read contact notes for" if names.empty? && event.nil?

    item = event && ctx.resolve_agenda_item(event, editable: false)
    raise "no event matching #{event.inspect} on their calendar" if event && item.nil?

    book     = AddressBook.new(ctx.user)
    found    = names.index_with { |name| book.match_contact(name) }
    missing  = found.select { |_name, contact| contact.nil? }.keys
    contacts = found.values.compact

    statuses = {}
    others   = []
    if item
      item.guests.includes(:contact).find_each { |guest|
        if guest.contact&.user_id == ctx.user.id
          contacts << guest.contact
          statuses[guest.contact_id.to_s] = guest.status
        else
          # Only a name, or someone else's contact on a shared calendar: who they are and where
          # they stand, never what that person has saved about them.
          others << "#{guest.display_name} (#{guest.status})"
        end
      }

      text = [item.name, item.notes].compact.join("\n").downcase
      on_event = ctx.user.contacts.select { |contact|
        [contact.name, *contact.nickname.to_s.split(",")].map { |word| word.strip.downcase }.compact_blank.any? { |word|
          text.match?(/\b#{Regexp.escape(word)}\b/)
        }
      }
      contacts += on_event
    end

    resolved = {
      contact_ids:  contacts.map(&:id).uniq,
      statuses:     statuses.presence,
      other_guests: others.presence,
      missing:      missing.presence,
      event:        item&.name,
    }.compact

    { summary: "Read contact notes", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    { title: "📇 #{payload[:event].presence || payload[:names]}", sub: "contact notes" }
  },
  execute:     ->(payload, ctx) {
    statuses = payload[:statuses].to_h.transform_keys(&:to_s)
    contacts = ctx.user.contacts.where(id: payload[:contact_ids]).order(:name)
    people   = contacts.map { |contact|
      {
        name:   [contact.name, contact.last_name].compact_blank.join(" "),
        status: statuses[contact.id.to_s],
        notes:  contact.notes.presence || "nothing saved",
      }.compact
    }

    {
      event:          payload[:event],
      people:         people,
      other_guests:   payload[:other_guests],
      not_contacts:   payload[:missing],
      event_had_none: (payload[:event] && people.empty? && payload[:other_guests].blank?) || nil,
    }.compact
  },
)
