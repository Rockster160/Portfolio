class Arcana::CrystalsController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user
  layout false, only: :show

  def index
    @crystals = current_user.crystals.order(updated_at: :desc)
  end

  def show
    @crystal = current_user.crystals.by(params[:id])
  end

  def update
    @crystal = current_user.crystals.by(params[:id])

    if @crystal.update(wrap_data: params[:crystal])
      render json: {}, status: :ok
    else
      render json: {}, status: :bad_request
    end
  end
end
