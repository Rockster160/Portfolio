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
end
