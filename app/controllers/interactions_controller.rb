# Everything a person did, newest first, each one opening onto the tree of
# what it set off - the executions it ran, the rows and devices it changed,
# the scheduled fires it armed - with an undo on anything that can still be
# walked back.
class InteractionsController < ApplicationController
  before_action :authorize_user

  PER_PAGE = 50

  def index
    scope = Interaction.where(user: current_user, parent_id: nil)
    scope = scope.where.not(kind: :indirect) if params[:background].blank?
    scope = scope.recent.includes(:effects, :reverts, executions: :task)
    @interactions = scope.page(params[:page]).per(PER_PAGE)
    @redo = Undo::Finder.newest_undo(current_user)
  end

  def undo
    interaction = Interaction.where(user: current_user).find(params[:id])
    if interaction.undone?
      redirect_back fallback_location: interactions_path, alert: "That's already been undone"
    else
      redirect_back fallback_location: interactions_path, notice: Undo.revert!(interaction).reply
    end
  rescue Undo::Blocked => e
    redirect_back fallback_location: interactions_path, alert: e.message
  end

  def redo
    redirect_back fallback_location: interactions_path, notice: Undo.redo(current_user)
  end
end
