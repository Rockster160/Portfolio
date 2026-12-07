require_relative "../script/app_store/config"

module AppStore
  # Lists' half of the release scripts (ios/script/app_store): who it is, where its project
  # lives, and the words its store listing and App Review start from.
  LISTS = Config.new(
    name:              "Lists",
    bundle_id:         "com.ardesian.lists",
    dir:               __dir__,
    sku:               "lists-ios",
    xcconfigs:         ["Config/Shared.xcconfig", "Config/Local.xcconfig"],
    new_app_name:      "Lists by Ardesian",
    first_note:        <<~TEXT.tr("\n", " ").strip,
      First build: log in, open a list with no signal, tick something off, close the app, and
      check it landed. Put the Lists widget on the home screen and pick the long-press menu's
      lists on the device's page.
    TEXT
    site:              "https://ardesian.com",
    support_url:       "https://ardesian.com/support",
    description:       <<~TEXT.tr("\n", " ").strip,
      Lists is the iPhone app for the lists in your ardesian.com account. A list opens
      straight away, with or without signal, and a change made offline is sent once the
      signal is back, even after the app is closed. Widgets and the app icon's menu open a
      list in one tap.
    TEXT
    keywords:          "lists,groceries,shopping,todo,checklist,offline,widgets",
    categories:        [
      ["Productivity", "PRODUCTIVITY"],
      ["Utilities", "UTILITIES"],
      ["Lifestyle", "LIFESTYLE"],
    ],
    review_notes:      <<~TEXT.tr("\n", " ").strip,
      Lists is the iPhone app for the lists in an ardesian.com account. Accounts are made on
      the website (ardesian.com/register); the app only signs in to one. Beyond the site, the
      app keeps a copy of the lists on the phone so they open and change offline, sends those
      changes in the background, and adds widgets, a Control Center control and Home Screen
      quick actions. It collects nothing beyond the lists themselves, sent only to the
      person's own account. The demo account holds sample data only.
    TEXT
    age_rating_steps:  [
      "Under Age Rating, click Set Up Age Rating (or Edit).",
      <<~TEXT.chomp,
        Answer None or No to each question: Lists has no mature content, gambling, chat
        between strangers or open web browsing (its web view only shows the person's own
        lists on ardesian.com).
      TEXT
      "Click Done, then Save at the top right.",
    ],
    app_privacy_steps: [
      "Under Data Collection, click Get Started (or Edit): yes, the app collects data.",
      <<~TEXT.chomp,
        Tick User Content: Other User Content (the lists and their items); Identifiers: User
        ID. Click Save.
      TEXT
      <<~TEXT.chomp,
        For each one: used for App Functionality, linked to the person's identity, not used
        for tracking.
      TEXT
      "Click Publish at the top right.",
    ],
    audience:          <<~TEXT.chomp,
      people with an ardesian.com account who keep their lists there, who install it from the
      link on their account's devices page
    TEXT
  )
end
