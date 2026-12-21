# Signing one of the apps in from a page in its web view: which app it is comes
# from the web view's user agent (AppDevice::APPS), what the phone is comes in
# `device[...]`, and the page that finishes it hands the phone its own device
# token, on the page rather than in a URL so it never lands in a log.
module AppSignIn
  extend ActiveSupport::Concern

  DEVICE_FIELDS = [:name, :platform, :model, :os_version, :app_version, :timezone].freeze

  included do
    helper_method :app_device_query
  end

  private

  # Signing in here makes a device, so a browser that wanders in is sent to the
  # site's own login instead of adding a phone that doesn't exist.
  def from_the_app
    @app = viewing_app
    return redirect_to(login_path) if @app.nil?

    @app_name = AppDevice::APPS.dig(@app, :name)
  end

  def set_device_params
    @device_params = params.fetch(:device, {}).permit(*DEVICE_FIELDS).to_h.symbolize_keys
  end

  # What the phone sent, carried on to the next of these pages so the device
  # is still named for it there.
  def app_device_query = { device: @device_params }.compact_blank

  def finish_app_sign_in(user)
    sign_in(user)
    @user = user
    @device, @token = AppDevice.issue!(
      user,
      app:          @app,
      name:         @device_params[:name].presence || "iPhone",
      platform:     app_platform,
      model:        @device_params[:model],
      os_version:   @device_params[:os_version],
      app_version:  @device_params[:app_version],
      timezone:     @device_params[:timezone],
      last_seen_at: Time.current,
    )
    cookies.permanent.signed[:app_device_id] = { value: @device.id, domain: :all, tld_length: 2 }
    response.headers["Cache-Control"] = "no-store"
    render "app_sessions/signed_in"
  end

  # An app from before iPad and Mac sends no platform, and was an iPhone.
  def app_platform
    platform = @device_params[:platform].to_s.to_sym
    AppDevice::PLATFORMS.key?(platform) ? platform : :ios
  end
end
