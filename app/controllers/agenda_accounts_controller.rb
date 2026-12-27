# Agenda's Account page: the username, the email, signing out, and deleting the
# account (AccountClosure).
class AgendaAccountsController < ApplicationController
  before_action :authorize_user, except: [:destroy]
  before_action :authorize_user_for_delete, only: [:destroy]

  def show
    @user = current_user
  end

  def update
    return update_theme if params[:user]&.key?(:dark_mode)
    return update_timezone if params[:user]&.key?(:timezone)
    return update_nickname if params[:user]&.key?(:nickname)

    email = params.dig(:user, :email).to_s.strip.downcase.presence
    refusal = email_refusal(email)
    return render(json: { message: refusal }, status: :unprocessable_entity) if refusal

    user = current_user
    user.email = email
    return render(json: { email: user.email.to_s }) if user.save

    render json: { message: user.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  def destroy
    return redirect_to(agenda_account_path, alert: admin_refusal) if current_user.admin?

    AccountClosure.new(current_user).close!
    sign_out
    render :deleted
  end

  private

  # Blank is "Match device", which the column holds as nil.
  def update_theme
    current_user.update!(dark_mode: params.dig(:user, :dark_mode).presence)
    render json: { dark_mode: current_user.dark_mode.to_s }
  end

  # The calendar redraws in the new zone when it next syncs, which going back to it does.
  def update_timezone
    zone = params.dig(:user, :timezone).to_s
    unless ActiveSupport::TimeZone[zone]
      return render(json: { message: "That isn't a time zone" }, status: :unprocessable_entity)
    end

    current_user.update!(timezone: zone)
    render json: { timezone: current_user.timezone }
  end

  # Everyone who has events or calendars with them sees it on their next sync.
  def update_nickname
    user = current_user
    return render(json: { nickname: user.nickname.to_s }) if user.update(nickname: params.dig(:user, :nickname))

    render json: { message: user.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  # An account that has already gone has nothing to delete.
  def authorize_user_for_delete
    redirect_to(login_path) if current_user.nil? || current_user.guest?
  end

  def admin_refusal = "An admin account can't be deleted from here."

  # People are added to calendars by email, so one email is one person.
  def email_refusal(email)
    return if email.nil?
    return "That isn't an email address" unless email.match?(URI::MailTo::EMAIL_REGEXP)

    "Someone else has that email" if User.by_email(email).where.not(id: current_user.id).exists?
  end
end
