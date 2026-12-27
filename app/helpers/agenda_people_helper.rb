module AgendaPeopleHelper
  PERMISSION_LABELS = {
    owner:  "Co-owner",
    editor: "Can add and change",
    viewer: "Can only look",
  }.freeze

  # Where their place in the iPhone app's TestFlight stands (AgendaTestflightWorker).
  TESTFLIGHT_LABELS = {
    sending:      "Adding them to the iPhone app's TestFlight",
    testing:      "In the iPhone app's TestFlight",
    external:     "Their email has the iPhone app's TestFlight link",
    team_invited: "Apple emailed them an invite to accept, then TestFlight follows",
    failed:       "Couldn't add them to TestFlight",
  }.freeze

  # What the person looking can choose for someone: co-owners are the owner's to choose.
  def permission_choices(agenda)
    return PERMISSION_LABELS if AgendaMembers.owner?(agenda, current_user)

    PERMISSION_LABELS.except(:owner)
  end

  def person_name(user)
    PersonNames.for(user, viewer: current_user)
  end

  # Where someone stands, one short phrase each: their account, then the app.
  # With their share, also whether the calendar waits to become theirs and,
  # for an admin, where TestFlight stands.
  def person_status(user, with_app: [], share: nil, agenda: nil)
    lines = []
    lines << "Hasn't made their account yet" if user.invited?
    lines << "Will own #{agenda&.name || "it"} once they join" if share&.becomes_owner?
    lines << "Has the Agenda app" if with_app.include?(user.id)
    lines << testflight_status(share) if share&.testflight_state.present? && current_user&.admin?
    lines.compact
  end

  def testflight_status(share)
    label = TESTFLIGHT_LABELS[share.testflight_state.to_sym]
    return label if share.testflight_note.blank?

    "#{label}: #{share.testflight_note}"
  end

  # TestFlight goes through the admin's App Store team, so only an admin offers it.
  def offer_testflight?(share)
    return false unless current_user&.admin? && share.user.email.present?

    link = AppDevice.install_url(:agenda)
    return false if link && !AppDevice.testflight?(link)

    share.testflight_state.blank? || share.testflight_state.to_sym.in?([:failed, :team_invited])
  end
end
