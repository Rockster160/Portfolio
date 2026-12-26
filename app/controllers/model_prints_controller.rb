# The Mini's side of slicing a model (~/code/Byte/model_prints.rb), authenticated by
# the Mac agent secret like every other call from it.
class ModelPrintsController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_around_action :open_interaction
  before_action :authorize_mac

  # Everything still waiting, with fresh links, for a Mini that was off.
  def waiting
    render json: { jobs: ModelPrint.still_waiting.order(:id).map(&:relay_payload) }
  end

  def update
    print = ModelPrint.find_by(id: params[:id])
    return head(:not_found) if print.nil?

    kept = (
      if params[:status].to_s == "failed"
        print.fail!(params[:error])
      else
        print.receive!(path: params.require(:path), seconds: params[:seconds])
      end
    )
    render json: { ok: true, kept: kept.present? }
  end

  private

  def authorize_mac
    head(:unauthorized) unless MacAgent.valid_secret?(request.headers["X-Mac-Agent-Secret"])
  end
end
