# A stretch of a voice hot link's recording, turned into words. Only the words
# come back: the watch sends them on itself once the whole thing is said, the
# same way a typed answer goes.
class Api::Ios::TranscriptionsController < Api::Ios::BaseController
  def create
    file = params.require(:file)
    text = AppDevices::Transcribe.call(current_user, file, prompt: params[:prompt])
    render json: { text: text }
  rescue AppDevices::Transcribe::Failed => e
    render json: { error: e.message }, status: :bad_gateway
  end
end
