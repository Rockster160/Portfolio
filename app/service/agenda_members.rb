# Who is on a shared calendar: adding someone by email or username, sending
# them what they need to get in, taking them off, and handing the calendar to
# a new owner. The People section of a calendar's settings is the only caller.
#
# Someone added by an email nobody has signed up with gets an account waiting
# for them (an invited user, like a list invite makes), already on the
# calendar, so making their account is the only step left; the welcome email
# carries the link that does it. Making someone the owner before then marks
# the calendar to become theirs the moment they make it (joined!).
class AgendaMembers
  class Refused < StandardError; end

  def initialize(agenda, by:)
    @agenda = agenda
    @by = by
  end

  # Owners manage who is on it. So does an admin who can see it, so someone
  # who set a calendar up for a family can still help after handing it over.
  def self.manageable_by?(agenda, user)
    return false if user.nil?

    agenda.owned_by?(user) || (user.admin? && agenda.visible_to?(user))
  end

  # Someone just made the account an invite was waiting on, or signed in to one
  # they had: each calendar marked to become theirs does now.
  def self.joined!(user)
    user.agenda_shares.where(becomes_owner: true).includes(agenda: :user).find_each do |share|
      new(share.agenda, by: share.agenda.user).transfer!(share)
    rescue Refused => e
      share.update!(becomes_owner: false)
      Rails.logger.warn("[AgendaMembers] #{share.agenda.name} stays put: #{e.message}")
    end
    AgendaTestflightWorker.perform_async if user.agenda_shares.exists?(testflight_state: :team_invited)
  end

  def add!(address, permission: :editor)
    user = find_or_invite(address)
    raise Refused, "#{address} already owns this calendar" if user.id == @agenda.user_id

    share = @agenda.agenda_shares.find_or_initialize_by(user: user)
    share.permission = permission
    added = share.new_record?
    share.testflight_state = :sending if added && testflight?(share)
    share.save!
    if added
      welcome!(share)
      AgendaTestflightWorker.perform_async(share.id) if share.testflight_state.present?
    end
    @agenda.broadcast!
    share
  end

  # The welcome email, with their account link and the app's link.
  def welcome!(share)
    CalendarWelcomeWorker.perform_async(share.id, @by&.id) if share.user.email.present?
  end

  # A place in the iPhone app's TestFlight (AgendaTestflightWorker). Only for
  # people an admin adds: anyone can sign up here, and joining TestFlight
  # before its public link opens means joining the admin's App Store team.
  def testflight!(share)
    return unless testflight?(share)

    share.update!(testflight_state: :sending, testflight_note: nil)
    AgendaTestflightWorker.perform_async(share.id)
  end

  def remove!(share)
    share.destroy!
    @agenda.broadcast!
  end

  # The calendar becomes theirs, and the old owner stays on it as an editor.
  # Someone still to make their account gets it when they do (joined!).
  def transfer!(share)
    new_owner = share.user
    return becomes_owner!(share) if new_owner.invited?
    if new_owner.agendas.by_param(@agenda.name).exists?
      raise Refused, "#{label(new_owner)} already has a calendar called #{@agenda.name}"
    end

    previous = @agenda.user
    Agenda.transaction do
      share.destroy!
      @agenda.update!(user: new_owner)
      @agenda.agenda_shares.find_or_create_by!(user: previous) { |kept| kept.permission = :editor }
    end
    @agenda.broadcast!
    AgendaShare.find_by(agenda: @agenda, user: previous)
  end

  def label(user)
    user.username.presence || user.email.to_s
  end

  private

  # Not once the site hands out the App Store's link: that installs it outright.
  def testflight?(share)
    return false unless @by&.admin? && share.user.email.present?

    link = AppDevice.install_url(:agenda)
    link.nil? || AppDevice.testflight?(link)
  end

  def becomes_owner!(share)
    Agenda.transaction do
      others = @agenda.agenda_shares.where(becomes_owner: true).where.not(id: share.id)
      others.find_each { |other| other.update!(becomes_owner: false) }
      share.update!(becomes_owner: true)
    end
    @agenda.broadcast!
    share
  end

  def find_or_invite(address)
    text = address.to_s.strip
    raise Refused, "Type an email or a username" if text.blank?
    return find_or_invite_by_email(text.downcase) if text.include?("@")

    user = User.by_username(text).first || @by.contacts.name_find(text)&.friend
    raise Refused, "Nobody goes by #{text}. Use their email to invite them." if user.nil?

    user
  end

  def find_or_invite_by_email(email)
    raise Refused, "#{email} isn't an email address" unless email.match?(URI::MailTo::EMAIL_REGEXP)

    found = User.by_email(email).first
    return found if found

    user = User.new(email: email)
    user.assign_invitation_token
    user.save!
    user
  end
end
