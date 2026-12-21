# Someone on a shared calendar, added to the iPhone app's TestFlight through the laptop, the one
# Mac holding the App Store Connect key (MacAgent.testflight). With no share it catches up
# everyone who has accepted Apple's team email since, which is what puts them in TestFlight.
#
# The share keeps the answer for the People page: `testing`, `external` (the public link in the
# welcome email is open to them), `team_invited` (Apple's email to join the team is on its way)
# or `failed`, with the reason in the note.
class AgendaTestflightWorker
  include Sidekiq::Worker

  # A sleeping laptop shows as `failed` with a retry button, rather than retrying unseen.
  sidekiq_options queue: :default, retry: false

  STATES = [:sending, :testing, :external, :team_invited, :failed].freeze

  def perform(share_id=nil)
    share_id ? invite(AgendaShare.find_by(id: share_id)) : sync
  end

  private

  def invite(share)
    return if share&.user&.email.blank?

    first_name, last_name = names_for(share)
    reply = MacAgent.testflight(
      app:        :agenda,
      action:     :invite,
      email:      share.user.email,
      first_name: first_name,
      last_name:  last_name,
    )
    if reply[:ok]
      share.update!(testflight_state: reply[:state], testflight_note: nil)
    else
      share.update!(testflight_state: :failed, testflight_note: reply[:error].to_s.truncate(200))
    end
    share.agenda.broadcast!
  end

  def sync
    reply = MacAgent.testflight(app: :agenda, action: :sync)
    return unless reply[:ok]

    emails = Array(reply[:testing]).map { |email| email.to_s.downcase }
    shares = AgendaShare.joins(:user).where("LOWER(users.email) IN (?)", emails)
    shares = shares.where("agenda_shares.testflight_state IS DISTINCT FROM ?", :testing)
    shares.includes(:agenda).find_each do |share|
      share.update!(testflight_state: :testing, testflight_note: nil)
      share.agenda.broadcast!
    end
  end

  # Apple wants a first and last name: their username or the first word of their email, and the
  # calendar's name, cut to what the laptop accepts (letters, spaces, ' . -).
  def names_for(share)
    user = share.user
    first = user.username.presence || user.email.split("@").first.split(/[^\p{L}]+/).find(&:present?)
    [
      clean(first, fallback: "Agenda").upcase_first,
      clean(share.agenda.name, fallback: "Member"),
    ]
  end

  def clean(text, fallback:)
    text.to_s.gsub(/[^\p{L}\p{M}' .-]/, " ").squish.first(64).presence || fallback
  end
end
