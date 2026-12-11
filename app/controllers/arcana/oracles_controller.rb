class Arcana::OraclesController < ApplicationController
  before_action :authorize_user

  def index
    @oracles = current_user.oracles.ordered
  end

  def new
    @oracle = current_user.oracles.new

    render :form
  end

  def edit
    @oracle = current_user.oracles.find(params[:id])

    render :form
  end

  def create
    @oracle = current_user.oracles.new(oracle_params)

    if @oracle.save
      redirect_to :arcana_oracles, notice: "Saved #{@oracle.name}"
    else
      render :form, status: :unprocessable_entity
    end
  end

  def update
    @oracle = current_user.oracles.find(params[:id])

    if @oracle.update(oracle_params)
      redirect_to :arcana_oracles, notice: "Saved #{@oracle.name}"
    else
      render :form, status: :unprocessable_entity
    end
  end

  def destroy
    @oracle = current_user.oracles.find(params[:id])
    @oracle.destroy

    redirect_to :arcana_oracles, notice: "Deleted #{@oracle.name}"
  end

  private

  def oracle_params
    params.require(:oracle).permit(:name, :instructions)
  end
end
