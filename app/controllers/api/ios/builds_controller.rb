# The watch says when the build it's running was made, under the phone's sign-in, so an install
# waiting on the watch comes off once it opens a newer one. The phone and Mac say so in their own
# device sync.
class Api::Ios::BuildsController < Api::Ios::BaseController
  def create
    app = current_device.app_key
    device = params[:device].to_s
    unless AppDevices::Installs::DEVICES[app].key?(device.to_sym)
      return render json: { message: "Unknown device" }, status: :unprocessable_entity
    end

    AppDevices::Installs.built!(current_device.user, app: app, device: device, built_at: params[:built_at])
    render json: {}
  end
end
