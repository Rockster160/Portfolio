# Their hot link pages, one at a time: the same pages the Hot links page
# makes, each at its own address.
Familiar::Talents.register(
  name:        :edit_hot_link_page,
  summary:     "Make, rename or remove one of their hot link pages: a page of their hot link " \
               "buttons at its own web address, for any phone, tablet or browser.",
  roster:      ->(user) { Familiar::HotLinks.pages_roster(user) },
  description: <<~TXT,
    Make a hot link page, rename one, or remove one. A hot link page shows
    their hot links as buttons, drawn like Apple Watch's, at its own address
    that opens in any browser: an old phone on the wall, a tablet, a laptop.
    Theirs are listed after this summary, each with its address.

    `page` is the name of one they have, to rename or remove it. A new one
    has no `page`: its name goes in `name`. Its address follows its name, so
    renaming one moves it. `remove: true` takes the page away; the hot links
    on it stay theirs.

    `links` is every hot link it shows afterwards, by title,
    comma-separated, first one first, up to #{AppDevices::HotLinkPages::MAX}.
    A page can't record a voice link or open a check-in, unless the link
    says what it does on that page instead.
  TXT
  args:        {
    page:   { type: :string, required: false, description: "The name of one they have, to rename or remove" },
    name:   { type: :string, required: false, description: "Its name, new or renamed" },
    links:  { type: :string, required: false, description: "Every hot link it shows afterwards, by title, comma-separated, in order" },
    remove: { type: :boolean, required: false, description: "true takes the page away" },
  },
  level:       2,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    user = ctx.user
    page = Familiar::HotLinks.page!(user, payload[:page]) if payload[:page].present?
    remove = ActiveModel::Type::Boolean.new.cast(payload[:remove])
    raise "say which page to remove" if remove && page.nil?

    name = payload[:name].presence || page&.dig("name")
    unless remove
      begin
        name = AppDevices::HotLinkPages.name!(user, name, except: page&.dig("id"))
      rescue ArgumentError => e
        raise e.message
      end
    end
    ids = Familiar::HotLinks.page_links!(user, payload[:links], page) unless remove || payload[:links].nil?
    verb = (
      if remove
        "Remove"
      elsif page
        "Change"
      else
        "Add"
      end
    )
    {
      summary:  "#{verb} the #{name} page?",
      resolved: {
        page_id: page&.dig("id"),
        name:    name,
        ids:     ids,
        remove:  remove,
        titles:  Familiar::HotLinks.titles(user, ids),
        verb:    verb,
      },
    }
  },
  label:       ->(payload, _ctx) {
    sub = payload[:remove] ? "removed" : Array(payload[:titles]).join(", ").presence
    { title: "#{payload[:name]} page", sub: sub.to_s }
  },
  execute:     ->(payload, ctx) {
    user = ctx.user
    id = payload[:page_id]
    if payload[:remove]
      AppDevices::HotLinkPages.destroy!(user, id)
    elsif id
      AppDevices::HotLinkPages.rename!(user, id, payload[:name])
    else
      id = AppDevices::HotLinkPages.create!(user, payload[:name])["id"]
    end
    AppDevices::HotLinkPages.save_links!(user, id, payload[:ids]) unless payload[:ids].nil?
    page = AppDevices::HotLinkPages.find(user, id)
    { name: payload[:name], verb: payload[:verb], url: (Familiar::HotLinks.page_url(page) if page) }
  },
  receipt:     ->(result, _ctx) {
    done = { "Remove" => "Removed", "Change" => "Changed", "Add" => "Added" }[result[:verb].to_s]
    ["#{done} the #{result[:name]} page ✓", result[:url]].compact.join(" ")
  },
)
