# Everything a person did, newest first, each one opening onto the tree of
# what it set off - the spells it cast, the rows and devices it changed,
# the vows it made - with a dispel on anything that can still be walked
# back.
class InteractionsController < ApplicationController
  before_action :authorize_user

  PER_PAGE = 50

  def index
    scope = Interaction.where(user: current_user, parent_id: nil)
    scope = scope.where.not(kind: :indirect) if params[:background].blank?
    scope = scope.recent.includes(:effects, :reverts, cast_logs: :spell)
    @interactions = scope.page(params[:page]).per(PER_PAGE)
    @recast = Dispel::Finder.newest_dispel(current_user)
  end

  def dispel
    interaction = Interaction.where(user: current_user).find(params[:id])
    if interaction.dispelled?
      redirect_back fallback_location: interactions_path, alert: "That's already been dispelled"
    else
      redirect_back fallback_location: interactions_path, notice: Dispel.revert!(interaction).reply
    end
  rescue Dispel::Blocked => e
    redirect_back fallback_location: interactions_path, alert: e.message
  end

  def recast
    redirect_back fallback_location: interactions_path, notice: Dispel.recast(current_user)
  end
end
