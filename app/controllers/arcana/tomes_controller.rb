class Arcana::TomesController < ApplicationController
  before_action :authorize_user
  skip_before_action :verify_authenticity_token

  def create
    tome = current_user.tomes.create!(tome_params)
    render json: { id: tome.id, name: tome.name }
  end

  def update
    tome = current_user.tomes.find(params[:id])
    tome.update!(tome_params)
    render json: { id: tome.id, name: tome.name }
  end

  def destroy
    tome = current_user.tomes.find(params[:id])
    tome.spells.update_all(tome_id: nil)
    tome.destroy!
    Spell.recompute_tree_order(current_user)
    head :ok
  end

  def toggle_collapsed
    tome = current_user.tomes.find(params[:id])
    tome.update!(collapsed: !tome.collapsed)
    render json: { collapsed: tome.collapsed }
  end

  private

  def tome_params
    params.permit(:name, :parent_id)
  end
end
