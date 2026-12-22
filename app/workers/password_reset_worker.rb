# Emails someone the link that sets a new password. Sent from here rather than
# the request, so asking takes as long for an account that has an email as for
# one that doesn't, and says nothing about which it was.
class PasswordResetWorker
  include Rails.application.routes.url_helpers, Sidekiq::Worker

  sidekiq_options queue: :default, retry: 2

  def perform(user_id)
    user = User.find_by(id: user_id)
    return if user&.email.blank?

    token = user.generate_token_for(:password_reset)
    link = app_password_reset_url(token: token)
    ApplicationMailer.password_reset(to: user.email, username: user.username, link: link, for_user: user).deliver_now
  end
end
