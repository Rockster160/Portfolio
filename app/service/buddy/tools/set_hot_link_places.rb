# Which hot links the watch and the app icon's menu show, and in what order:
# the same choice the Hot links page makes under each place.
Buddy::Tools.register(
  name:        :set_hot_link_places,
  summary:     "Choose which of their hot links Apple Watch or the app icon's long-press menu " \
               "shows, and in what order.",
  roster:      ->(user) { Buddy::HotLinks.places_roster(user) },
  description: <<~TXT,
    Set which hot links one place shows, in order: the `watch` (Apple Watch,
    up to #{AppDevices::HotLinkPlaces::PLACES[:watch]}) or the `phone_menu`
    (the app icon's long-press menu, up to #{AppDevices::HotLinkPlaces::PLACES[:phone_menu]}).
    What each shows now is listed after this summary.

    `links` is the FULL list for that place afterwards, by title,
    comma-separated, first one first: to add one, keep the ones already
    there; to move one, pass them all in the new order; to take one off,
    leave it out. A hot link taken off a place is still theirs and still
    shows everywhere else.

    The watch can't open a page or a web link, and only the watch opens a
    folder.
  TXT
  args:        {
    place: { type: :enum, values: %i[watch phone_menu], required: true, description: "The place to set" },
    links: { type: :string, required: true, description: "Every hot link it shows afterwards, by title, comma-separated, in order" },
  },
  level:       2,
  routinable:  false,
  confirm:     ->(payload, ctx) {
    user = ctx.user
    place = Buddy::HotLinks.place!(payload[:place])
    asked = Buddy::HotLinks.split(payload[:links])
    links = asked.map { |words| Buddy::HotLinks.find!(user, words) }.uniq
    max = AppDevices::HotLinkPlaces::PLACES[place]
    name = Buddy::HotLinks::PLACE_NAMES[place]
    raise "#{name} holds #{max} hot links" if links.size > max

    links.each { |link|
      next if AppDevices::HotLinkPlaces.runs_in?(place, link)

      raise "#{name} can't run #{link["title"]}, which #{Buddy::HotLinks.phrase(user, link)}"
    }
    titles = links.pluck("title")
    {
      summary:  "Show #{titles.to_sentence.presence || "nothing"} on #{name}?",
      resolved: { place: place, ids: links.pluck("id"), titles: titles },
    }
  },
  label:       ->(payload, _ctx) {
    name = Buddy::HotLinks::PLACE_NAMES[payload[:place].to_s.to_sym]
    { title: name.to_s.upcase_first, sub: Array(payload[:titles]).join(", ").presence || "nothing" }
  },
  execute:     ->(payload, ctx) {
    revert = Buddy::HotLinks.save!(ctx.user, nil, { payload[:place] => payload[:ids] })
    { place: payload[:place], revert: revert }
  },
  receipt:     ->(result, _ctx) {
    "#{Buddy::HotLinks::PLACE_NAMES[result[:place].to_s.to_sym].to_s.upcase_first} updated ✓"
  },
)
