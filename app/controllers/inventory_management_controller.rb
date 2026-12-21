class InventoryManagementController < ApplicationController
  include AnswersForBoxes

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  layout "quick_actions"

  def show
    boxes = current_user.inventory_boxes.where(parent_key: nil).ordered.with_photos.includes(:user)
    # Their own first, then what each other person shared.
    @boxes = boxes.sort_by.with_index { |box, idx| [box.user_id == current_user.id ? 0 : box.user_id, idx] }
  end

  def box # boxes#show
    @box = current_user.inventory_boxes.from_key(params[:id])
    @boxes = [@box]
    @crumbs = @box.hierarchy_data || []
    @open = 1

    render :show
  end

  def create
    parent = box_named(params[:parent_key]) if params[:parent_key].present?
    BoxAccess.edit!(current_user, parent) if parent
    # A box filed into a shared one belongs to whoever shared it.
    box = (parent&.user || current_user).boxes.create!(box_params)

    serialize box, viewer: current_user
  end

  def update
    if params[:box_id].present?
      box = current_user.inventory_boxes.find(params[:box_id])
      BoxAccess.edit!(current_user, box)
      if params.key?(:parent_key) && params[:parent_key].presence != box.parent_key
        BoxAccess.move!(current_user, box, (box_named(params[:parent_key]) if params[:parent_key].present?))
      end
      box.update!(box_params)

      # When dropping INTO a box, set sort_order to appear at top
      # (child_ids may be incomplete due to lazy loading)
      if params[:insert_at_top].present?
        siblings = box.parent&.boxes || box.user.boxes.where(parent_key: nil)
        max_sort = siblings.maximum(:sort_order) || 0
        box.update!(sort_order: max_sort + 1)
      end

      # Fix empty attribute if it's out of sync
      if params[:reset_empty].present?
        actual_empty = box.boxes.empty?
        box.update!(empty: actual_empty) if box.empty != actual_empty
      end
    end

    # Skip child_ids sorting when insert_at_top is used (lazy loading means child_ids is incomplete)
    # child_ids contains param_keys (not numeric ids) since Box.primary_key = "param_key"
    if params[:child_ids].present? && params[:insert_at_top].blank?
      parent_scope = (
        if params[:parent_key].present?
          Box.editable_by(current_user).where(parent_key: params[:parent_key])
        else
          current_user.boxes.where(parent_key: nil)
        end
      )
      boxes = parent_scope.where(param_key: params[:child_ids])
      ordered_boxes = params[:child_ids].map { |key| boxes.detect { |b| b.param_key == key } }.compact

      box_count = ordered_boxes.size
      ordered_boxes.each_with_index do |box, idx|
        box.update!(sort_order: box_count - idx)
      end
    end

    serialize box, viewer: current_user
  end

  def destroy
    box = current_user.inventory_boxes.find(params[:box_id])
    BoxAccess.remove!(current_user, box)
    box.destroy!
    box.parent.update!(empty: true) if box.parent && box.parent.boxes.empty?

    serialize box, merge: { deleted: true }
  end

  # Photos of what's actually inside a box, so "which tote is the camping gear
  # in" has an answer you can look at. Attaching goes through ImageIntake:
  # an unreadable HEIC and a 30MB PNG are refused here on exactly the terms
  # they're refused in a familiar thread, rather than on a second set written out again.
  def attach_image
    box = current_user.inventory_boxes.from_key(params[:box_id])
    BoxAccess.edit!(current_user, box)
    images = ImageIntake.call(params[:files])
    return render json: { error: images.error }, status: :unprocessable_entity unless images.ok?

    images.blobs.each { |blob|
      image = box.images.create!(user: current_user)
      image.file.attach(blob)
    }
    box.broadcast!
    # A photo uploaded straight onto a box never passed through a conversation,
    # so this is the only chance to say what it is. Without it the picture is
    # findable only by already knowing which box it is in, which is the half of
    # the question somebody searching does not have.
    DescribeImageWorker.enqueue_for(
      user: current_user, blobs: images.blobs, taken_at: Time.current, box_key: box.param_key,
    )

    serialize box.reload, viewer: current_user
  end

  def remove_image
    box = current_user.inventory_boxes.from_key(params[:box_id])
    BoxAccess.edit!(current_user, box)
    image = box.images.find_by(id: params[:image_id])
    return render json: { error: "no image #{params[:image_id]} on that box" }, status: :not_found if image.nil?

    image.destroy!
    box.broadcast!

    serialize box.reload, viewer: current_user
  end

  # What the household can do with every box that has no sharing set on it.
  def default_sharing
    current_user.update!(household_box_access: params[:access])

    render json: { data: { access: current_user.household_box_access } }
  end

  def export
    boxes = if params[:within].present?
      current_user.boxes.within(params[:within])
    else
      current_user.boxes
    end

    format = params[:format] || "csv"

    case format
    when "json"
      data = build_nested_export(boxes)
      respond_to do |f|
        f.json { render json: { data: data } }
        f.html {
          send_data data.to_json,
            filename: "inventory_export_#{Time.current.strftime("%Y%m%d")}.json",
            type:     "application/json"
        }
      end
    else # csv
      csv_data = generate_csv_export(boxes)
      respond_to do |f|
        f.csv {
          send_data csv_data,
            filename: "inventory_export_#{Time.current.strftime("%Y%m%d")}.csv",
            type:     "text/csv"
        }
        f.html {
          send_data csv_data,
            filename: "inventory_export_#{Time.current.strftime("%Y%m%d")}.csv",
            type:     "text/csv"
        }
        f.json { render json: { data: csv_data } }
      end
    end
  end

  def import
    file = params[:file]
    format = params[:format] || (file&.original_filename&.end_with?(".json") ? "json" : "csv")
    parent_key = params[:parent_key]

    result = InventoryImporter.new(current_user, format: format, parent_key: parent_key).import(file)

    if result[:success]
      render json: { data: { imported: result[:count], boxes: result[:boxes].map { |box| box.serialize(viewer: current_user) } } }
    else
      render json: { error: result[:error] }, status: :unprocessable_entity
    end
  end

  def restore
    # Restore is a no-op for now since we don't have soft delete
    # This endpoint exists for future undo functionality
    box_id = params[:box_id]

    # For now, just return an error since we can't actually restore
    render json: { error: "Restore not available - item was permanently deleted" }, status: :unprocessable_entity
  end

  private

  def box_params
    params.permit(:name, :notes, :description, :icon, :parent_key).tap { |whitelist|
      whitelist[:parent_key] = whitelist[:parent_key].presence if whitelist.key?(:parent_key)
    }
  end

  def box_named(param_key)
    current_user.inventory_boxes.find_by(param_key: param_key) ||
      raise(BoxAccess::Refused, "that box isn't in the inventory any more")
  end

  def build_nested_export(boxes)
    root_boxes = boxes.where(parent_key: nil).ordered

    build_children = ->(parent) {
      {
        param_key:   parent.param_key,
        name:        parent.name,
        notes:       parent.notes,
        description: parent.description,
        children:    parent.contents.map { |child| build_children.call(child) },
      }
    }

    root_boxes.map { |box| build_children.call(box) }
  end

  def generate_csv_export(boxes)
    require "csv"

    CSV.generate(headers: true) do |csv|
      csv << %w[param_key name notes description hierarchy parent_key]

      boxes.ordered.each do |box|
        csv << [
          box.param_key,
          box.name,
          box.notes,
          box.description,
          box.hierarchy,
          box.parent_key,
        ]
      end
    end
  end
end
