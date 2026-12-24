# The apps' login page. An app opens it in its web view and hands over what
# the phone is; a good password signs the web view in and issues the phone its
# own device token for that app. See AppSignIn.
class AppSessionsController < ApplicationController
  include AppSignIn

  before_action :from_the_app
  before_action :set_device_params

  def new
    @user = User.new
  end

  def create
    @user = User.attempt_login(params.dig(:user, :username).to_s, params.dig(:user, :password).to_s)
    if @user.nil? || @user.guest?
      @user = User.new(username: params.dig(:user, :username))
      @user.errors.add(:base, "That username or email and password don't match an account.")
      return render(:new, status: :unprocessable_entity)
    end

    finish_app_sign_in(@user)
  end
end
