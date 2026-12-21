# Forgot password: the apps' login links here, the person names their account,
# and the email on it gets a link that sets a new one. The link opens wherever
# the phone opens links, usually Safari, so these pages work outside the apps
# too.
class AppPasswordsController < ApplicationController
  include AppSignIn

  before_action :set_device_params
  before_action :set_app_name
  before_action :find_from_token, only: [:edit, :update]

  def new; end

  def edit; end

  # The same answer whether or not the account exists or has an email, so the
  # page can't be used to find out who has one.
  def create
    name = params[:account].to_s.strip
    user = User.by_username(name).first || User.by_email(name).first if name.present?
    PasswordResetWorker.perform_async(user.id) if user&.email.present?
    @sent = true
    render :new
  end

  def update
    return render(:edit) if @expired

    password = params[:password].to_s
    @error = "Use 8 to 32 characters." unless password.length.between?(8, 32)
    if @error.nil? && !@user.update(password: password, password_confirmation: password)
      @error = "That didn't save."
    end
    return render(:edit, status: :unprocessable_entity) if @error

    @done = true
    render :edit
  end

  private

  def set_app_name
    @app = viewing_app
    @app_name = AppDevice::APPS.dig(@app, :name) || "Ardesian"
  end

  def find_from_token
    @token = params[:token].to_s
    @user = User.find_by_token_for(:password_reset, @token)
    @expired = @user.nil?
  end
end
