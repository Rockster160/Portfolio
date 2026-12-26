# Where a calendar's sign-up link leads (Agenda#join_token). Anyone who has it
# can make an account, or sign in to the one they have, and be on the
# calendar, then get the app from the welcome page. Whoever runs the calendar
# makes the link on its People page, and can swap it for a new one or turn it
# off there.
class CalendarLinksController < ApplicationController
  include AppSignIn

  before_action :set_agenda
  before_action :set_device_params, only: [:show, :create]

  def show
    return redirect_to(day_path, notice: "You're already on #{@agenda.name}") if member?

    # Logging in instead comes back here, to the Join button.
    store_previous_url
    @user = User.new
  end

  def create
    signup = AccountSignup.new(
      username: params.dig(:user, :username),
      email:    params.dig(:user, :email),
      password: params.dig(:user, :password),
      timezone: @device_params[:timezone].presence || params.dig(:user, :timezone),
    )
    @user = signup.user
    unless signup.save
      @resent_to = signup.email if signup.invite_resent?
      return render(:show, status: :unprocessable_entity)
    end

    members.join!(@user)
    @app = viewing_app
    return finish_app_sign_in(@user) if @app

    sign_in(@user)
    redirect_to calendar_welcome_path
  end

  # Someone already signed in, pressing Join.
  def join
    return store_and_login if current_user.nil? || current_user.guest?

    members.join!(current_user)
    redirect_to calendar_welcome_path
  end

  private

  def set_agenda
    token = params[:token].to_s
    @agenda = Agenda.find_by(join_token: token) if token.present?
    render(:gone, status: :not_found) if @agenda.nil?
  end

  def members = AgendaMembers.new(@agenda, by: @agenda.user)

  def signed_in? = current_user.present? && !current_user.guest?

  def member? = signed_in? && @agenda.visible_to?(current_user)
end
