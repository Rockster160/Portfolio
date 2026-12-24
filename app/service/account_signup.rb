# Making an account from a username, a password and, if they give one, an
# email: the apps' sign-up page, and a calendar invite's link, which finishes
# the account the invite made for them.
#
# An email that already belongs to someone is refused rather than taken over.
# When it belongs to an invite nobody has accepted yet, the invite is sent
# again instead, because only its link proves the email is theirs.
class AccountSignup
  attr_reader :user, :email

  # timezone: the zone of the phone or browser making the account, which its times are shown in.
  def initialize(username:, password:, email: nil, invited: nil, timezone: nil)
    @username = username.to_s.squish
    @password = password.to_s
    @email = email.to_s.strip.downcase.presence
    @invited = invited
    @timezone = timezone
    @user = invited || User.new
  end

  # True once the account is saved; otherwise `user.errors` says why, or
  # `invite_resent?` says the invite went out again.
  def save
    user.assign_attributes(username: @username, password: @password, password_confirmation: @password)
    user.timezone = @timezone if @timezone.present?
    return claim_invite if @invited

    return false unless email_free?

    user.email = @email
    user.role = :standard
    user.save
  end

  def invite_resent? = @invite_resent.present?

  private

  def claim_invite
    user.invitation_token = nil
    user.role = :standard
    user.save
  end

  def email_free?
    return true if @email.nil?

    unless @email.match?(URI::MailTo::EMAIL_REGEXP)
      user.errors.add(:email, "isn't an email address")
      return false
    end

    owner = User.by_email(@email).first
    return true if owner.nil?

    if owner.invited?
      resend_invite(owner)
      return false
    end

    user.errors.add(:base, "That email already has an account. Log in instead.")
    false
  end

  def resend_invite(invited)
    invited.agenda_shares.find_each { |share| CalendarWelcomeWorker.perform_async(share.id) }
    @invite_resent = true
  end
end
