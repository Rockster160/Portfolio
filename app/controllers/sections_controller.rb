class SectionsController < ApplicationController
  before_action :set_list
  before_action :set_section, only: [:edit, :update, :destroy]

  def create
    @section = @list.sections.new(section_params)

    if @section.save
      invoke(:added, @section)
      redirect_to @list, notice: "Section created."
    else
      redirect_to @list, alert: @section.errors.full_messages.join(", ")
    end
  end

  def update
    if @section.update(section_params)
      invoke(:changed, @section)
      redirect_to @list, notice: "Section updated."
    else
      redirect_to @list, alert: @section.errors.full_messages.join(", ")
    end
  end

  def destroy
    ListItem.unscoped.where(section_id: @section.id).update_all(section_id: nil)
    @section.destroy
    invoke(:removed, @section)
    redirect_to @list, notice: "Section deleted."
  end

  private

  def invoke(action, section)
    # added | changed | removed
    return if section.blank?

    invoke_scope(:section, section.with_arcana_attrs(action: action))
  end

  def set_list
    @list = List.find(params[:list_id])
  end

  def set_section
    @section = @list.sections.find(params[:id])
  end

  def section_params
    params.require(:section).permit(:name, :color)
  end
end
