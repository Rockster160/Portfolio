class BoxesController < ApplicationController
  include AnswersForBoxes

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  def index
    found = InventorySearch.call(user: current_user, query: params[:q], within: params[:within])

    render json: {
      data:  found.boxes.map { |box| box.serialize(include_hierarchy_ids: true, viewer: current_user) },
      total: found.total,
      near:  found.near,
    }
  end

  def show
    @open = current_box.level
    render partial: "inventory_management/box", locals: { box: current_box }
  end

  def batch
    ids = params[:ids]&.split(",")&.map(&:strip)
    return render json: { data: {} } if ids.blank?

    found = current_user.inventory_boxes.where(param_key: ids).pluck(:param_key)
    inside = current_user.inventory_boxes.where(parent_key: found).ordered.with_photos.includes(:user)
    inside = inside.group_by(&:parent_key)
    result = found.index_with { |id|
      inside.fetch(id, []).map { |child| child.serialize(viewer: current_user) }
    }

    render json: { data: result }
  end

  private

  def current_box
    current_user.inventory_boxes.find(params[:id])
  end
end
