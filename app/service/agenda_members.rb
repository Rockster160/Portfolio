# Who is on a shared calendar: adding someone by email or username, sending
# them what they need to get in, taking them off, and handing the calendar to
# a new owner. The People section of a calendar's settings is the only caller.
#
# Someone added by an email nobody has signed up with gets an account waiting
# for them (an invited user, like a list invite makes), already on the
# calendar, so making their account is the only step left; the welcome email
# carries the link that does it. Someone who already has an account is asked
# instead (AgendaShareInvite): no email, a notification, and nothing of the
# calendar until they accept. Making someone the owner before then marks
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

  # Only whoever's calendar it is, so not a co-owner or an admin: taking someone else off it,
  # handing it over, and making or unmaking a co-owner.
  def self.owner?(agenda, user) = user.present? && agenda.user_id == user.id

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

  # The share, for someone new or already on it; the invite, for anyone else.
  # `who` is what was typed (an email or a username), or one of the adder's
  # contacts picked from the search.
  def add!(who, permission: :editor)
    owner_only!("make someone a co-owner") if permission.to_s == "owner"
    user = who.is_a?(Contact) ? person_for(who) : find_or_invite(who)
    raise Refused, "#{label(user)} already owns this calendar" if user.id == @agenda.user_id
    return ask!(user, permission) unless user.invited? || @agenda.agenda_shares.exists?(user: user)

    share = @agenda.agenda_shares.find_or_initialize_by(user: user)
    owner_only!("change a co-owner") if share.persisted? && share.owner?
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

  # Someone who opened the calendar's sign-up link joins by themselves, so
  # there is nobody to ask and nothing to email. The link is all the
  # permission they have, so they come in able to add and change events.
  def join!(user)
    return if user.id == @agenda.user_id

    share = @agenda.agenda_shares.find_or_create_by!(user: user) { |made| made.permission = :editor }
    @agenda.agenda_share_invites.where(user: user).destroy_all
    @agenda.broadcast! if share.previously_new_record?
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

  def change!(share, permission)
    owner_only!("make someone a co-owner") if permission.to_s == "owner"
    owner_only!("change a co-owner") if share.owner?

    share.update!(permission: permission)
    @agenda.broadcast!
  end

  # Anyone can take themselves off.
  def remove!(share)
    owner_only!("remove people") unless share.user_id == @by&.id

    share.destroy!
    @agenda.broadcast!
    # Whoever left isn't on it to hear that, and their open pages still show it.
    Agenda.signal!([share.user_id])
  end

  # Takes back an invite that hasn't been answered, for the owner or whoever sent it.
  def withdraw!(invite)
    owner_only!("take back someone else's invite") unless invite.invited_by_id == @by&.id

    invite.destroy!
  end

  # The calendar becomes theirs, and the old owner stays on it as an editor.
  # Someone still to make their account gets it when they do (joined!).
  def transfer!(share)
    owner_only!("make someone else the owner")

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
    PersonNames.for(user, viewer: @by)
  end

  private

  def owner_only!(action)
    return if self.class.owner?(@agenda, @by)

    raise Refused, "Only #{label(@agenda.user)} can #{action}"
  end

  def ask!(user, permission)
    invite = @agenda.agenda_share_invites.find_or_initialize_by(user: user)
    invite.permission = permission
    invite.invited_by ||= @by
    invite.save!
    invite
  end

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

  # A contact is the account it's linked to, or else whoever has its email,
  # someone new if nobody does.
  def person_for(contact)
    return contact.friend if contact.friend

    emails = contact.email.to_s.split(/[\s,;]+/)
    email = emails.find { |part| part.match?(URI::MailTo::EMAIL_REGEXP) }
    if email.nil?
      name = [contact.name, contact.last_name].compact_blank.join(" ")
      raise Refused, "#{name} has no account or email to invite. Type their email instead."
    end

    find_or_invite_by_email(email.downcase)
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
