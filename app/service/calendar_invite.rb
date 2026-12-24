# The welcome someone added to a shared calendar gets by email: who added them,
# the link that makes their account (or signs them in, if they have one), and
# how to get the Agenda app.
class CalendarInvite
  include Rails.application.routes.url_helpers

  TESTFLIGHT = "https://apps.apple.com/app/testflight/id899247664".freeze

  # by: who added them, when known; the calendar's owner otherwise.
  def initialize(share, by: nil)
    @share = share
    @user = share.user
    @agenda = share.agenda
    @by = by
  end

  # Logged as the mail of whoever shared the calendar (its owner when nobody
  # is named), about the share it welcomes.
  def mail
    { to: @user.email, subject: subject, body: body, for_user: @by || @agenda.user, about: @share }
  end

  def subject
    "#{inviter} added you to the #{@agenda.name} calendar"
  end

  def body
    <<~TEXT
      Hi,

      #{inviter} added you to the #{@agenda.name} calendar. #{what_they_can_do}

      #{account_step}

      #{app_step}#{elsewhere_step}
    TEXT
  end

  private

  # Someone who can only look is told so, rather than promised the adding the others can do.
  def what_they_can_do
    if @share.viewer?
      return "You can see everything on it, and answer the events you're asked to."
    end

    "You can add events and ask the others to them, and they show up for everyone straight away."
  end

  def app_step
    link = AppDevice.install_url(:agenda)
    return "" if link.nil?

    return "On an iPhone, get the Agenda app from the App Store: #{link}\n\n" unless AppDevice.testflight?(link)

    "On an iPhone, get the Agenda app: install TestFlight from the App Store " \
      "(#{TESTFLIGHT}), then open #{link} on the phone and tap Install. Sign in to the app " \
      "with your username and password.\n\n"
  end

  # Someone with an account already has the calendar's address in the line above.
  def elsewhere_step
    return "" unless @user.invited?

    "On any other phone or computer, the calendar is at #{day_url}"
  end

  def account_step
    return "Sign in with your username to see it: #{day_url}" unless @user.invited?

    link = calendar_join_url(token: @user.invitation_token)
    "First, pick a username and password for your account: #{link}"
  end

  def inviter
    (@by || @agenda.user)&.username.presence || "Someone"
  end

  def default_url_options
    defaults = Rails.application.routes.default_url_options
    defaults.presence || { host: "ardesian.com", protocol: "https" }
  end
end
