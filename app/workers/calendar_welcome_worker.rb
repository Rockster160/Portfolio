# The welcome someone added to a shared calendar gets by email (CalendarInvite).
class CalendarWelcomeWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 3

  # added_by_id: who added them, named in the welcome.
  def perform(share_id, added_by_id=nil)
    share = AgendaShare.find_by(id: share_id)
    return if share&.user&.email.blank?

    invite = CalendarInvite.new(share, by: User.find_by(id: added_by_id))
    ApplicationMailer.calendar_invite(**invite.mail).deliver_now
  end
end
