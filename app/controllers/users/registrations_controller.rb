class Users::RegistrationsController < ApplicationController
  protect_from_forgery with: :exception
  before_action :unauthorize_user, :set_invitation_token

  def new
    @user = User.new
    @joining = invited_to_calendars
  end

  def guest_signup
    create_guest_user

    redirect_to previous_url, notice: "Welcome! We've created you a guest account. We'll " \
                                      "save your changes on your browser. If you want access from another devise, please visit the " \
                                      "account page to finish setting your account up."
  end

  def create
    @invitation_token = params.dig(:user, :invitation_token)
    if @invitation_token.present?
      @user = User.where.not(invitation_token: nil).find_by(invitation_token: @invitation_token)
      @user ||= User.new(user_params)
      @user.assign_attributes(user_params)
      @user.invitation_token = nil
    else
      @user = User.new(user_params)
    end

    if @user.save
      sign_in @user
      redirect_to previous_url
    else
      @user.invitation_token = @invitation_token
      @joining = invited_to_calendars
      render :new
    end
  end

  private

  def set_invitation_token
    @invitation_token = params.dig(:user, :invitation_token) || params[:invitation_token]
    @invitation_hash = @invitation_token.present? ? { invitation_token: @invitation_token } : nil
  end

  # The calendars an invite puts them on, named on the page so it's clear what
  # the account is for.
  def invited_to_calendars
    return [] if @invitation_token.blank?

    invited = User.where.not(invitation_token: nil).find_by(invitation_token: @invitation_token)
    invited ? invited.shared_agendas.order(:name).pluck(:name) : []
  end

  def user_params
    params.require(:user).permit(:username, :password, :password_confirmation, :timezone)
  end
end
