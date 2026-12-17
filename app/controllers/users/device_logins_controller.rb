class Users::DeviceLoginsController < ApplicationController
  before_action :authorize_user, only: [:show, :status]

  # Every visit mints a fresh credential and retires the last one, so the
  # "New code" link is just this page again.
  def show
    @device_login = DeviceLoginToken.issue!(current_user)
    # Where the signed-in device goes next: a page on this site only. Set when
    # the link is for a wall tablet (`bin/tablet setup`), which takes the link as
    # text, so the page shows it to copy.
    @destination  = url_from(params[:to])
    @claim_url    = device_login_claim_url(@device_login.plain_token, to: @destination)
    # A standalone SVG leads with an XML prologue, which is not valid inline in
    # an HTML document — the <svg> element on its own is. Keep from <svg on.
    @qr_svg = Qr.to_svg(@claim_url, level: :m, module_size: 8)[/<svg\b.*/m]
  end

  # Polled by the page showing the code, so it can blank the code out the
  # moment the other device has used it. A token that no longer exists was
  # replaced by a newer page.
  def status
    record = current_user.device_login_tokens.find_by(id: params[:id])

    render json: { status: record&.status || :replaced }
  end

  def claim
    user = DeviceLoginToken.claim_token(params[:token])

    if user.nil?
      return redirect_to(
        login_path,
        alert: "That sign-in link has already been used or expired. Generate a new one and try again.",
      )
    end

    sign_in user
    redirect_to url_from(params[:to]) || root_path, notice: "Signed in as #{user.username}."
  end
end
