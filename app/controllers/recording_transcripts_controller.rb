# The Mini's side of transcribing a recording (~/code/Byte/transcriptions.rb),
# authenticated by the Mac agent secret like every other call from it.
class RecordingTranscriptsController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_around_action :open_interaction
  before_action :authorize_mac

  # Everything still waiting, with fresh links, for the Mini to work through
  # when its Mac agent starts: whatever couldn't reach it while it was off.
  def waiting
    render json: { jobs: RecordingTranscript.still_waiting.order(:id).map(&:relay_payload) }
  end

  # The transcript, or why there isn't one. An answer for an older version is
  # dropped: a newer request is already on its way.
  def update
    transcript = RecordingTranscript.find_by(id: params[:id])
    return head(:not_found) if transcript.nil?

    kept = (
      if params[:status].to_s == "failed"
        transcript.fail!(version: params[:version], error: params[:error])
      else
        transcript.receive!(version: params[:version], result: params.require(:result))
      end
    )
    render json: { ok: true, kept: kept.present? }
  end

  private

  def authorize_mac
    head(:unauthorized) unless MacAgent.valid_secret?(request.headers["X-Mac-Agent-Secret"])
  end
end
