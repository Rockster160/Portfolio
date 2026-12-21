# The running app's own values for the variables named, as fingerprints (see
# EnvFingerprint). The secret comes in a header, which is never logged, rather
# than a param, which is.
class Api::V1::EnvFingerprintsController < Api::V1::BaseController
  skip_before_action :verify_authenticity_token
  before_action :authorize_admin

  def create
    names = Array(params[:names]).map(&:to_s)
    secret = request.headers["X-Fingerprint-Secret"].to_s
    refusal = EnvFingerprint.refusal(names, secret)
    return render(json: { message: refusal }, status: :unprocessable_entity) if refusal

    render json: { pid: Process.pid, fingerprints: EnvFingerprint.for(names, secret) }
  end
end
