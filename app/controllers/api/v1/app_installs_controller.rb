# A change to an app names the devices it needs installing on (`bin/ios <app> needs mac`), each of
# which gets an item on the list until it opens a newer build.
class Api::V1::AppInstallsController < Api::V1::BaseController
  skip_before_action :verify_authenticity_token

  def create
    waiting = AppDevices::Installs.needed!(current_user, app: params[:app], devices: params[:devices])
    render json: { waiting: waiting }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  def link
    return head(:forbidden) unless current_user.admin?
    return head(:not_found) unless AppDevice::APPS.key?(params[:app].to_s.to_sym)

    AppDevice.save_install_url(params[:app], params[:url])
    render json: { app: params[:app], url: AppDevice.install_url(params[:app]) }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end
end
