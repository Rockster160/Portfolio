module AgendaPeopleHelper
  PERMISSION_LABELS = {
    owner:  "Co-owner",
    editor: "Can add and change",
    viewer: "Can only look",
  }.freeze

  def person_name(user)
    user.username.presence || user.email.presence || "Someone"
  end

  # Where someone stands, one short phrase each: their account, then the app.
  def person_status(user, with_app: [])
    lines = []
    lines << "Hasn't made their account yet" if user.invited?
    lines << "Has the Calendar app" if with_app.include?(user.id)
    lines
  end
end
