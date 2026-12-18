require_relative "../script/app_store/config"

module AppStore
  # Calendar's half of the release scripts (ios/script/app_store): who it is, where its project
  # lives, and the words its store listing and App Review start from.
  CALENDAR = Config.new(
    name:              "Calendar",
    bundle_id:         "com.ardesian.calendar",
    dir:               __dir__,
    sku:               "calendar-ios",
    xcconfigs:         ["Config/Shared.xcconfig", "Config/Local.xcconfig"],
    new_app_name:      "Calendar by Ardesian",
    first_note:        <<~TEXT.tr("\n", " ").strip,
      First build: log in, turn notifications on, and check the week shows in both portrait and
      landscape. Have someone invite you to an event, answer it from the notification's Going,
      Maybe or Can't go without opening the app, and check the answer landed. Put the Up next
      widget on the home screen.
    TEXT
    site:              "https://ardesian.com",
    support_url:       "https://ardesian.com/support",
    description:       <<~TEXT.tr("\n", " ").strip,
      Calendar is the iPhone app for a family's shared calendar on ardesian.com. The week shows
      everyone's events side by side, and an event can be added or changed from the phone. When
      someone invites you to an event, the notification has Going, Maybe and Can't go, so you can
      answer without opening the app. The Up next widget shows what's coming on the home screen
      and the lock screen.
    TEXT
    keywords:          "calendar,family,shared,events,invitations,schedule,week,widget",
    categories:        [
      ["Productivity", "PRODUCTIVITY"],
      ["Lifestyle", "LIFESTYLE"],
      ["Utilities", "UTILITIES"],
    ],
    review_notes:      <<~TEXT.tr("\n", " ").strip,
      Calendar is the iPhone app for a shared calendar in an ardesian.com account. Accounts are
      made on the website (ardesian.com/register); the app only signs in to one. Beyond the site,
      the app sends notifications for event invitations, whose Going, Maybe and Can't go buttons
      answer the invitation without opening the app, and adds an Up next widget and a New event
      quick action. It collects nothing beyond the calendar's events and the person's account
      id, sent only to the person's own account. The demo account holds sample data only.
    TEXT
    age_rating_steps:  [
      "Under Age Rating, click Set Up Age Rating (or Edit).",
      <<~TEXT.chomp,
        Answer None or No to each question: Calendar has no mature content, gambling, chat
        between strangers or open web browsing (its web view only shows the person's own
        calendar on ardesian.com).
      TEXT
      "Click Done, then Save at the top right.",
    ],
    app_privacy_steps: [
      "Under Data Collection, click Get Started (or Edit): yes, the app collects data.",
      <<~TEXT.chomp,
        Tick User Content: Other User Content (the calendar's events and the answers to
        invitations); Identifiers: User ID. Click Save.
      TEXT
      <<~TEXT.chomp,
        For each one: used for App Functionality, linked to the person's identity, not used
        for tracking.
      TEXT
      "Click Publish at the top right.",
    ],
    audience:          <<~TEXT.chomp,
      people invited to a shared calendar on ardesian.com, who install it from the link on
      their account's devices page
    TEXT
    # Family added to a calendar on the site, who aren't on the Apple team: their invite
    # email carries this group's public link.
    external_group:    "Calendar members",
    site_app:          :calendar,
  )
end
