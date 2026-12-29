# Deleting an account and what's in it, from its Account page. A calendar of
# theirs that other people are on goes to one of those people instead, so
# leaving doesn't take the family's calendar with it; everything else of theirs
# goes with the account, and every phone signed in to it is signed out.
class AccountClosure
  def initialize(user)
    @user = user
  end

  def close!
    User.transaction(requires_new: true) {
      hand_over_shared_calendars
      clear_calendar_answers
      @user.destroy!
    }
  rescue ActiveRecord::InvalidForeignKey
    @user.reload
    User.transaction { strip! }
  end

  private

  # The person who has been on it longest takes it over, among those who have
  # made their account; a calendar nobody else is on is deleted with the account.
  def hand_over_shared_calendars
    @user.agendas.find_each { |agenda|
      heir = agenda.agenda_shares.joins(:user).where(users: { invitation_token: nil })
      heir = heir.where.not(user_id: @user.id).where.not(users: { role: :guest }).order(:created_at).first
      next if heir.nil?

      agenda.update!(name: free_name(agenda, heir.user))
      AgendaMembers.new(agenda, by: @user).transfer!(heir)
    }
    @user.agendas.reset
  end

  # Its own name, numbered when the person taking it over has one called that already: two of
  # someone's calendars can't share a name.
  def free_name(agenda, heir)
    names = [agenda.name] + (2..).lazy.map { |number| "#{agenda.name} #{number}" }.first(50)
    names.find { |name|
      [heir.agendas, @user.agendas.where.not(id: agenda.id)].none? { |theirs| theirs.by_param(name).exists? }
    }
  end

  # Something of theirs that other people share, such as a household, holds on
  # to the account, so it stays as a row with nothing left that says who it was:
  # no name, email, phone or password, no calendars, and no phone signed in.
  def strip!
    hand_over_shared_calendars
    clear_calendar_answers
    @user.agendas.destroy_all
    @user.agenda_shares.destroy_all
    @user.app_devices.destroy_all
    @user.push_subs.destroy_all
    @user.update_columns( # rubocop:disable Rails/SkipsModelValidations
      username:         nil,
      email:            nil,
      phone:            nil,
      invitation_token: nil,
      password_digest:  BCrypt::Password.create(SecureRandom.hex(32)),
      role:             User.roles[:guest],
    )
  end

  # Their answers to events go, and events they asked people to stay asked.
  def clear_calendar_answers
    AgendaInvitation.where(user_id: @user.id).destroy_all
    asked = AgendaInvitation.where(invited_by_id: @user.id)
    asked.update_all(invited_by_id: nil) # rubocop:disable Rails/SkipsModelValidations
  end
end
