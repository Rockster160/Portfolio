# Their hot links, one at a time: the same library the Hot links page edits,
# saved the same way, so every phone picks the change up at once.
Familiar::Talents.register(
  name:         :edit_hot_link,
  summary:      "Add, change or remove one of their hot links: the buttons on their phone, " \
                "watch and hot link pages (Hot Links widget, the app icon's long-press menu, " \
                "Apple Watch) that run a command, message Familiar, toggle a list item and the like.",
  roster:       ->(user) { Familiar::HotLinks.roster(user) },
  description:  <<~TXT,
    Add a hot link, change one, or remove one. A hot link is a button they
    tap on their phone or watch: in the Hot Links widget, the app icon's
    long-press menu, Apple Watch, the Shortcuts app and their hot link
    pages. Theirs are listed after this summary, each with what it does.

    `link` is the title of one they already have, to change or remove it.
    A new one has no `link`: its name goes in `title`. Only what's passed
    changes, so renaming one is `link` plus `title`. `remove: true` takes it
    away from everywhere it shows.

    `kind` is what a tap does, and `value` is what that needs:
      command      runs a command. value: the words, like "start the car"
      log          logs an event when it's tapped. value: its name, like
                   "Water"
      familiar     sends you a message. value: the message
      prompt       asks `question`, then sends the answer to you, or as a
                   command with `send_as: "command"`; `prefix` goes before it
      voice        on the watch, opens the mic on a tap and sends what's
                   said to you, as a command with `send_as: "command"`, or
                   onto a list with `send_as: "list"` and the list as value;
                   `prefix` goes before it
      spell        casts one of their spells. value: its name
      ritual       runs one of their rituals. value: its name
      invocation   invokes an Arcana scope. value: the scope
      list_toggle  checks `item` off a list, or back on. value: the list
      open         opens a page of the app. value: its path, like "/lists"
      url          opens a web link. value: the link
      check_in     opens a check-in. value: its id
      folder       holds other hot links on the watch. `links`: their
                   titles, comma-separated, in order
    A new one with no `kind` runs a command. `data` is JSON handed to a
    spell or an invoked scope.

    Not every list runs every kind: the watch can't open a page, a link or
    a check-in, the app icon's menu and pages can't record a voice link, and
    the app icon's menu can't open a folder. `instead_kind` and
    `instead_value` say what it does in such a list instead, the same kinds
    and values as above (for a prompt, the value is its question):
    `instead_on` names the list (watch, phone_menu or a page's name), and
    left out it's every list it's in or going to that can't run it.
    `instead_kind: "none"` takes that away.

    `icon` is the picture: an emoji, one of their uploaded icons by name, or
    a plain word like Coffee, Car, Light, Dog, Water. Everywhere draws it but
    the app icon's menu, which shows symbols only, so a link there with an
    emoji or upload needs `symbol` (a plain word the same way).
    `color` is a color name or a #hex, for the ring around its button.
    `subtitle` shows under the title in the app icon's menu. A hot link
    waits in the phone's queue when there's no signal and sends once there
    is; `wait: true` is for when they want to see the reply on the tap, and
    it fails with no signal.

    `show_on` puts it at the end of the `watch`, the `phone_menu` (the app
    icon's long-press menu), `both`, or one of their hot link pages by its
    name. `in_folder` puts it at the end of a folder, by the folder's title.
  TXT
  args:         {
    link:          { type: :string, required: false, description: "The title of one they have, to change or remove" },
    remove:        { type: :boolean, required: false, description: "true takes the hot link away" },
    title:         { type: :string, required: false, description: "Its title, new or renamed" },
    kind:          { type: :enum, values: AppDevices::HotLinks::KINDS, required: false, description: "What a tap does" },
    value:         { type: :string, required: false, description: "What the kind needs: the command, event, message, spell, ritual, scope, list, path or link" },
    item:          { type: :string, required: false, description: "list_toggle: the item to check off" },
    question:      { type: :string, required: false, description: "prompt: the question asked on a tap" },
    prefix:        { type: :string, required: false, description: "prompt or voice: words put before the answer" },
    send_as:       { type: :enum, values: %i[familiar command list], required: false, description: "prompt or voice: where the answer goes; list is for voice only" },
    data:          { type: :string, required: false, description: "spell or invocation: a JSON object handed to the spell or scope" },
    links:         { type: :string, required: false, description: "folder: the titles of the hot links in it, in order, comma-separated" },
    icon:          { type: :string, required: false, description: "An emoji, an uploaded icon's name, or a plain word" },
    symbol:        { type: :string, required: false, description: "A plain word for the symbol the app icon's menu shows in place of its icon" },
    instead_on:    { type: :string, required: false, description: "The list instead_kind is for: watch, phone_menu or a page's name" },
    instead_kind:  { type: :enum, values: AppDevices::HotLinks::INSTEAD_KINDS + [:none], required: false, description: "What it does in a list that can't run its kind" },
    instead_value: { type: :string, required: false, description: "What instead_kind needs" },
    color:         { type: :string, required: false, description: "A color name or #hex" },
    subtitle:      { type: :string, required: false, description: "Shown under the title in the app icon's menu" },
    wait:          { type: :boolean, required: false, description: "true when they want to see the reply on the tap" },
    show_on:       { type: :string, required: false, description: "watch, phone_menu, both, or a hot link page's name" },
    in_folder:     { type: :string, required: false, description: "The folder it goes in, by title" },
  },
  gated_values: {
    kind:         { log: :events, spell: :arcana, invocation: :arcana, list_toggle: :lists, check_in: :summons },
    instead_kind: { log: :events, spell: :arcana, invocation: :arcana },
  },
  level:        2,
  ritual_step:  false,
  confirm:      ->(payload, ctx) {
    user = ctx.user
    named = Familiar::HotLinks.named(user, payload[:link], payload[:title])
    existing = Familiar::HotLinks.find!(user, named) if named
    remove = ActiveModel::Type::Boolean.new.cast(payload[:remove])
    raise "say which hot link to remove" if remove && existing.nil?

    link = remove ? existing : Familiar::HotLinks.build(user, payload, existing)
    change = { remove: remove, folder: payload[:in_folder], show_on: payload[:show_on] }
    # Worked out now to catch what's wrong, and again when it runs, from
    # whatever is saved by then.
    Familiar::HotLinks.changed(user, link, **change)
    verb = remove ? "Remove" : (existing ? "Change" : "Add")
    {
      summary:  "#{verb} the #{link["title"]} hot link?",
      resolved: {
        hot_link: link,
        change:   change,
        title:    link["title"],
        does:     (remove ? "removed" : Familiar::HotLinks.does(user, link)),
        verb:     verb,
      },
    }
  },
  label:        ->(payload, _ctx) { { title: payload[:title].to_s, sub: payload[:does].to_s } },
  execute:      ->(payload, ctx) {
    change = payload[:change].to_h.symbolize_keys
    list, places = Familiar::HotLinks.changed(ctx.user, payload[:hot_link].to_h, **change)
    Familiar::HotLinks.save!(ctx.user, list, places)
    { title: payload[:title], verb: payload[:verb] }
  },
  receipt:      ->(result, _ctx) {
    done = { "Remove" => "Removed", "Change" => "Changed", "Add" => "Added" }[result[:verb].to_s]
    "#{done} the #{result[:title]} hot link ✓"
  },
)
