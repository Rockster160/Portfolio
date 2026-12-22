require_relative "../script/app_store/config"

module AppStore
  # Agenda's half of the release scripts (ios/script/app_store): who it is, where its project
  # lives, and the words its store listing and App Review start from.
  AGENDA = Config.new(
    name:              "Agenda",
    bundle_id:         "com.ardesian.agenda",
    dir:               __dir__,
    sku:               "agenda-ios",
    xcconfigs:         ["Config/Shared.xcconfig", "Config/Local.xcconfig"],
    new_app_name:      "Agenda by Ardesian",
    first_note:        <<~TEXT.tr("\n", " ").strip,
      First build: make an account or log in, turn notifications on, and check it opens to today.
      Have someone invite you to an event, answer it from the notification's Going, Maybe or
      Can't go without opening the app, and check the answer landed. Put the Up next widget on the
      home screen.
    TEXT
    site:              "https://ardesian.com",
    support_url:       "https://ardesian.com/support/agenda",
    privacy_url:       "https://ardesian.com/privacy-policy/agenda",
    description:       <<~TEXT.tr("\n", " ").strip,
      Agenda is the iPhone app for a family's shared calendar. It opens to today, with everyone's
      events together, and an event can be added by typing it the way you'd say it. Invite the
      family by email, and when someone asks you to an event, the notification has Going, Maybe
      and Can't go, so you can answer without opening the app. The Up next widget shows what's
      coming on the home screen and the lock screen.
    TEXT
    keywords:          "calendar,family,shared,events,invitations,schedule,week,widget",
    categories:        [
      ["Productivity", "PRODUCTIVITY"],
      ["Lifestyle", "LIFESTYLE"],
      ["Utilities", "UTILITIES"],
    ],
    review_notes:      <<~TEXT.tr("\n", " ").strip,
      Agenda is the iPhone app for a family's shared calendar. An account is made in the app
      (Create an account on the first screen) or from a calendar invite's email, and is deleted
      in the app under Settings (the cog), Account, Delete account. The demo account is on a
      family calendar with sample events and invitations waiting for an answer; deleting it
      removes it, so please leave that for last. Beyond the calendar pages, the app sends
      notifications for event invitations, whose Going, Maybe and Can't go buttons answer
      without opening the app, and adds an Up next widget and a New event quick action. It
      collects nothing beyond the calendar's events and the person's account, sent only to their
      own account.
    TEXT
    age_rating_steps:  [
      "Under Age Rating, click Set Up Age Rating (or Edit).",
      <<~TEXT.chomp,
        Answer None or No to each question: Agenda has no mature content, gambling, chat
        between strangers or open web browsing (its web view only shows the person's own
        calendars on ardesian.com).
      TEXT
      "Click Done, then Save at the top right.",
    ],
    app_privacy_steps: [
      "Under Data Collection, click Get Started (or Edit): yes, the app collects data.",
      <<~TEXT.chomp,
        Tick Contact Info: Email Address (an account's email, when they add one); User Content:
        Other User Content (the calendar's events and the answers to invitations); Identifiers:
        User ID (the username) and Device ID (the phone's push token). Click Save.
      TEXT
      <<~TEXT.chomp,
        For each one: used for App Functionality, linked to the person's identity, not used
        for tracking.
      TEXT
      "Click Publish at the top right.",
    ],
    audience:          <<~TEXT.chomp,
      families sharing a calendar, who make an account in the app or from an invite's email
    TEXT
    # People added to a calendar on the site: their welcome email carries this group's public
    # link, which opens once Beta App Review passes a build. Until then bin/testers invites them
    # to the team instead.
    external_group:    "Agenda members",
    # supportedDestinations (project.yml) makes the app target iPhone and iPad.
    ipad:              true,
  )
end
