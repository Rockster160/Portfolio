# Where a calendar invite's email leads: the account the invite made for them,
# waiting for a username and password, so picking those is the whole job. Then
# a page saying what they're on and how to get the app, or, when the link was
# opened in one of the apps, the app signed straight in. See AccountSignup.
class CalendarJoinsController < ApplicationController
  include AppSignIn

  before_action :authorize_user, only: [:welcome]
  before_action :set_invited, only: [:show, :create]
  before_action :set_device_params, only: [:show, :create]

  def show
    @user = @invited
  end

  def create
    signup = AccountSignup.new(
      username: params.dig(:user, :username),
      password: params.dig(:user, :password),
      invited:  @invited,
      timezone: @device_params[:timezone].presence || params.dig(:user, :timezone),
    )
    @user = signup.user
    return render(:show, status: :unprocessable_entity) unless signup.save

    @app = viewing_app
    return finish_app_sign_in(@user) if @app

    sign_in(@user)
    redirect_to calendar_welcome_path
  end

  def welcome
    @agendas = current_user.shared_agendas.includes(:user).order(:name)
    @app_link = AppDevice.install_url(:agenda)
    @has_app = current_user.app_devices.active.exists?(app: :agenda)
  end

  private

  def set_invited
    @invited = User.where.not(invitation_token: nil).find_by(invitation_token: params[:token].to_s)
    return if @invited.present?
    return redirect_to(day_path) if current_user.present? && !current_user.guest?

    redirect_to(login_path, notice: "That invite has been used. Sign in to see the calendar.")
  end
end
