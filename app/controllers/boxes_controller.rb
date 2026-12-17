class BoxesController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  def index
    found = InventorySearch.call(user: current_user, query: params[:q], within: params[:within])

    render json: {
      data:  found.boxes.map { |box| box.serialize(include_hierarchy_ids: true) },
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

    result = {}
    ids.each do |id|
      box = current_user.boxes.find_by(param_key: id) || current_user.boxes.find_by(id: id)
      next unless box

      result[id] = box.contents.map { |child|
        {
          id:          child.id,
          param_key:   child.param_key,
          name:        child.name,
          notes:       child.notes,
          description: child.description,
          hierarchy:   child.hierarchy,
          parent_key:  child.parent_key,
          empty:       child.empty,
          sort_order:  child.sort_order,
        }
      }
    end

    render json: { data: result }
  end

  private

  def current_box
    current_user.boxes.find(params[:id])
  end
end
