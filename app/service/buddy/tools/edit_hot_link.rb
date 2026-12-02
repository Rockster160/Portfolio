# Their hot links, one at a time: the same library the Hot links page edits,
# saved the same way, so every phone picks the change up at once.
Buddy::Tools.register(
  name:         :edit_hot_link,
  summary:      "Add, change or remove one of their hot links: the buttons on their phone " \
                "and watch (Hot Links widget, the app icon's long-press menu, Apple Watch) " \
                "that run a command, message Buddy, toggle a list item and the like.",
  roster:       ->(user) { Buddy::HotLinks.roster(user) },
  description:  <<~TXT,
    Add a hot link, change one, or remove one. A hot link is a button they
    tap on their phone or watch: in the Hot Links widget, the app icon's
    long-press menu, Apple Watch and the Shortcuts app. Theirs are listed
    after this summary, each with what it does.

    `link` is the title of one they already have, to change or remove it.
    A new one has no `link`: its name goes in `title`. Only what's passed
    changes, so renaming one is `link` plus `title`. `remove: true` takes it
    away from everywhere it shows.

    `kind` is what a tap does, and `value` is what that needs:
      command      runs a command. value: the words, like "start the car"
      log          logs an event when it's tapped. value: its name, like
                   "Water"
      buddy        sends you a message. value: the message
      prompt       asks `question`, then sends the answer to you, or as a
                   command with `send_as: "command"`; `prefix` goes before it
      task         runs one of their Jil tasks. value: its name
      routine      runs one of their routines. value: its name
      trigger      fires a Jil trigger. value: the trigger's name
      list_toggle  checks `item` off a list, or back on. value: the list
      open         opens a page of the app. value: its path, like "/lists"
      url          opens a web link. value: the link
      check_in     opens a check-in. value: its id
      folder       holds other hot links on the watch. `links`: their
                   titles, comma-separated, in order
    A new one with no `kind` runs a command. `data` is JSON handed to a task
    or trigger.

    `icon` is a plain word for the picture: Coffee, Car, Light, Dog, Water.
    `color` is a color name or a #hex, for the ring around its button.
    `subtitle` shows under the title in the app icon's menu. A hot link
    waits in the phone's queue when there's no signal and sends once there
    is; `wait: true` is for when they want to see the reply on the tap, and
    it fails with no signal.

    `show_on` puts it at the end of the `watch`, the `phone_menu` (the app
    icon's long-press menu) or `both`. `in_folder` puts it at the end of a
    folder, by the folder's title.
  TXT
  args:         {
    link:      { type: :string, required: false, description: "The title of one they have, to change or remove" },
    remove:    { type: :boolean, required: false, description: "true takes the hot link away" },
    title:     { type: :string, required: false, description: "Its title, new or renamed" },
    kind:      { type: :enum, values: AppDevices::HotLinks::KINDS, required: false, description: "What a tap does" },
    value:     { type: :string, required: false, description: "What the kind needs: the command, event, message, task, routine, trigger, list, path or link" },
    item:      { type: :string, required: false, description: "list_toggle: the item to check off" },
    question:  { type: :string, required: false, description: "prompt: the question asked on a tap" },
    prefix:    { type: :string, required: false, description: "prompt: words put before the answer" },
    send_as:   { type: :enum, values: %i[buddy command], required: false, description: "prompt: where the answer goes" },
    data:      { type: :string, required: false, description: "task or trigger: a JSON object handed to it" },
    links:     { type: :string, required: false, description: "folder: the titles of the hot links in it, in order, comma-separated" },
    icon:      { type: :string, required: false, description: "A plain word for its icon" },
    color:     { type: :string, required: false, description: "A color name or #hex" },
    subtitle:  { type: :string, required: false, description: "Shown under the title in the app icon's menu" },
    wait:      { type: :boolean, required: false, description: "true when they want to see the reply on the tap" },
    show_on:   { type: :enum, values: %i[watch phone_menu both], required: false, description: "Where it shows" },
    in_folder: { type: :string, required: false, description: "The folder it goes in, by title" },
  },
  gated_values: { kind: { log: :events, task: :jil, trigger: :jil, list_toggle: :lists, check_in: :prompts } },
  level:        2,
  routinable:   false,
  confirm:      ->(payload, ctx) {
    user = ctx.user
    named = Buddy::HotLinks.named(user, payload[:link], payload[:title])
    existing = Buddy::HotLinks.find!(user, named) if named
    remove = ActiveModel::Type::Boolean.new.cast(payload[:remove])
    raise "say which hot link to remove" if remove && existing.nil?

    link = remove ? existing : Buddy::HotLinks.build(user, payload, existing)
    change = { remove: remove, folder: payload[:in_folder], show_on: payload[:show_on] }
    # Worked out now to catch what's wrong, and again when it runs, from
    # whatever is saved by then.
    Buddy::HotLinks.changed(user, link, **change)
    verb = remove ? "Remove" : (existing ? "Change" : "Add")
    {
      summary:  "#{verb} the #{link["title"]} hot link?",
      resolved: {
        hot_link: link,
        change:   change,
        title:    link["title"],
        does:     (remove ? "removed" : Buddy::HotLinks.phrase(user, link)),
        verb:     verb,
      },
    }
  },
  label:        ->(payload, _ctx) { { title: payload[:title].to_s, sub: payload[:does].to_s } },
  execute:      ->(payload, ctx) {
    change = payload[:change].to_h.symbolize_keys
    list, places = Buddy::HotLinks.changed(ctx.user, payload[:hot_link].to_h, **change)
    revert = Buddy::HotLinks.save!(ctx.user, list, places)
    { title: payload[:title], verb: payload[:verb], revert: revert }
  },
  receipt:      ->(result, _ctx) {
    done = { "Remove" => "Removed", "Change" => "Changed", "Add" => "Added" }[result[:verb].to_s]
    "#{done} the #{result[:title]} hot link ✓"
  },
)
