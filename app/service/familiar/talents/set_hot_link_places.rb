# Which hot links the watch, the app icon's menu and each hot link page show,
# and in what order: the same choice the Hot links page makes under each place.
Familiar::Talents.register(
  name:        :set_hot_link_places,
  summary:     "Choose which of their hot links Apple Watch, the app icon's long-press menu or " \
               "one of their hot link pages shows, and in what order.",
  roster:      ->(user) { Familiar::HotLinks.places_roster(user) },
  description: <<~TXT,
    Set which hot links one place shows, in order: the `watch` (Apple Watch,
    up to #{AppDevices::HotLinkPlaces::PLACES[:watch]}), the `phone_menu`
    (the app icon's long-press menu, up to #{AppDevices::HotLinkPlaces::PLACES[:phone_menu]}),
    or one of their hot link pages by its name (up to
    #{AppDevices::HotLinkPages::MAX}). What each shows now is listed after
    this summary.

    `links` is the FULL list for that place afterwards, by title,
    comma-separated, first one first: to add one, keep the ones already
    there; to move one, pass them all in the new order; to take one off,
    leave it out. A hot link taken off a place is still theirs and still
    shows everywhere else.

    A hot link shows only where it runs, by itself or by what it does there
    instead (`edit_hot_link` with `instead_kind`): the watch can't open a
    page or a web link, the app icon's menu can't open a folder, and only
    the watch records a voice link.
  TXT
  args:        {
    place: { type: :string, required: true, description: "watch, phone_menu, or the name of one of their hot link pages" },
    links: { type: :string, required: true, description: "Every hot link it shows afterwards, by title, comma-separated, in order" },
  },
  level:       2,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    user = ctx.user
    place = Familiar::HotLinks.place!(user, payload[:place])
    asked = Familiar::HotLinks.split(payload[:links])
    links = asked.map { |words| Familiar::HotLinks.find!(user, words) }.uniq
    max = Familiar::HotLinks.place_max(place)
    name = Familiar::HotLinks.place_name(user, place)
    raise "#{name} holds #{max} hot links" if links.size > max

    links.each { |link|
      next if AppDevices::HotLinkPlaces.runs_in?(Familiar::HotLinks.runs_as(place), link, place)

      raise "#{name} can't run #{link["title"]}, which #{Familiar::HotLinks.phrase(user, link)}"
    }
    titles = links.pluck("title")
    {
      summary:  "Show #{titles.to_sentence.presence || "nothing"} on #{name}?",
      resolved: { place: place, name: name, ids: links.pluck("id"), titles: titles },
    }
  },
  label:       ->(payload, _ctx) {
    { title: payload[:name].to_s.upcase_first, sub: Array(payload[:titles]).join(", ").presence || "nothing" }
  },
  execute:     ->(payload, ctx) {
    Familiar::HotLinks.save!(ctx.user, nil, { payload[:place] => payload[:ids] })
    { name: payload[:name] }
  },
  receipt:     ->(result, _ctx) { "#{result[:name].to_s.upcase_first} updated ✓" },
)
