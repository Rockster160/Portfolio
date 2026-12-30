class Users::SessionsController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :show_guest_banner
  before_action :remember_return, only: [:new]
  before_action :unauthorize_user, :set_invitation_token, except: [:destroy, :become, :unbecome, :signed_in],
    unless: :guest_account?
  before_action :authorize_user_or_guest, only: [:destroy]

  def new
    @user = User.new
  end

  # Asked by an open page that was refused something, to tell being signed out from anything else.
  def signed_in
    response.headers["Cache-Control"] = "no-store"
    render json: { signed_in: user_signed_in? && !guest_account? }
  end

  def create
    return head(:bad_request) unless login_fields?

    @user = User.attempt_login(user_params[:username], user_params[:password])

    if @user.present?
      merge_user_accounts
      sign_in @user
      move_user_lists_to_user
      redirect_to previous_url
    else
      @user = User.new(username: user_params[:username])
      @user.errors.add(:base, "Username and password combination not found.")
      render :new
    end
  end

  def destroy
    sign_out
    redirect_to login_path
  end

  # Already viewing as someone, the admin behind it can switch straight to
  # somebody else.
  def become
    return head(:forbidden) unless (impersonator || current_user)&.admin?

    target = User.find(params[:id])
    start_impersonating(target)
    redirect_to(navigable_path(params[:return_to]) || root_path, notice: "Now viewing as #{target.username || target.id}")
  end

  def unbecome
    return redirect_to(root_path) unless impersonating?

    stop_impersonating
    redirect_to(navigable_path(params[:return_to]) || root_path)
  end

  private

  # Where a page that found itself signed out wants to come back to.
  def remember_return
    path = navigable_path(params[:return_to].to_s)
    session[:forwarding_url] = path if path
  end

  # Login scanners post `user` as a plain string rather than a set of fields.
  def login_fields?
    params[:user].is_a?(ActionController::Parameters)
  end

  def set_invitation_token
    @invitation_token ||= (params[:user][:invitation_token] if login_fields?) || params[:invitation_token]
    @invitation_hash = @invitation_token.present? ? { invitation_token: @invitation_token } : nil
  end

  def merge_user_accounts
    return unless current_user&.guest?

    @user.merge_account(current_user)
  end

  # Someone invited by an email they don't sign in with brings what they were
  # invited to, lists and calendars, onto the account they signed in to.
  def move_user_lists_to_user
    return if @invitation_token.blank?

    temp_user = User.where.not(invitation_token: nil).find_by(invitation_token: @invitation_token)
    return if temp_user.nil?

    temp_user.user_lists.find_each do |user_list|
      @user.user_lists.find_or_create_by(list_id: user_list.list_id)
    end
    temp_user.agenda_shares.includes(:agenda).find_each do |share|
      next if share.agenda.user_id == @user.id

      @user.agenda_shares.find_or_create_by!(agenda: share.agenda) { |kept|
        kept.permission = share.permission
        kept.becomes_owner = share.becomes_owner
        kept.testflight_state = share.testflight_state
        kept.testflight_note = share.testflight_note
      }
      share.agenda.broadcast!
    end
    temp_user.destroy
    AgendaMembers.joined!(@user)
  end

  def user_params
    params.require(:user).permit(:username, :password)
  end
end
