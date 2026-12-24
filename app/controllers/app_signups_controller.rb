# The apps' sign-up page: a username, a password and, if they like, an email,
# and the phone is signed in on the new account straight away. See
# AccountSignup and AppSignIn.
class AppSignupsController < ApplicationController
  include AppSignIn

  before_action :from_the_app
  before_action :set_device_params

  def new
    @user = User.new
  end

  def create
    signup = AccountSignup.new(**signup_params)
    return finish_app_sign_in(signup.user) if signup.save

    @user = signup.user
    @resent_to = signup.email if signup.invite_resent?
    render :new, status: :unprocessable_entity
  end

  private

  def signup_params
    fields = params.expect(user: [:username, :email, :password, :timezone])
    {
      username: fields[:username],
      email:    fields[:email],
      password: fields[:password],
      timezone: @device_params[:timezone].presence || fields[:timezone],
    }
  end
end
