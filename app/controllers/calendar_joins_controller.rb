# Where a calendar invite's email leads: the sign-up page with their invite
# already filled in, so picking a username and password is the whole job, and
# then a page saying what they're on and how to get the app.
class CalendarJoinsController < ApplicationController
  before_action :authorize_user, only: [:welcome]

  def show
    invited = User.where.not(invitation_token: nil).find_by(invitation_token: params[:token].to_s)
    if invited.nil?
      return redirect_to(calendar_path) if current_user.present? && !current_user.guest?

      return redirect_to(login_path, notice: "That invite has been used. Sign in to see the calendar.")
    end

    session[:forwarding_url] = calendar_welcome_path
    redirect_to register_path(invitation_token: invited.invitation_token)
  end

  def welcome
    @agendas = current_user.shared_agendas.includes(:user).order(:name)
    @app_link = AppDevice.install_url(:calendar)
    @has_app = current_user.app_devices.active.where(app: :calendar).exists?
  end
end
