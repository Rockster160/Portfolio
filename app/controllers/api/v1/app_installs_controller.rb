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

  # When an app's TestFlight build ends, from its bin/testflight, or `released` from its
  # bin/release, after which it doesn't matter. See AppDevices::BuildExpiry.
  def expiry
    return head(:forbidden) unless current_user.admin?
    return head(:not_found) unless AppDevice::APPS.key?(params[:app].to_s.to_sym)

    expiry = AppDevices::BuildExpiry.new(current_user, params[:app])
    params[:released].present? ? expiry.released! : expiry.uploaded!(params[:expires_at])
    render json: { app: params[:app], expires_at: expiry.current&.iso8601 }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end
end
