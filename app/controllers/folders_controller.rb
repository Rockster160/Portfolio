class FoldersController < ApplicationController
  before_action :authorize_user_or_guest, :set_folder

  def index
    @folders = current_user.folders.order(updated_at: :desc).where(folder_id: nil)
    @pages = current_user.pages.order(updated_at: :desc).where(folder_id: nil)
  end

  # A folder made from a page with subpages keeps that page beside them under the
  # same name, and it reads as the folder's introduction, the same as a README.
  def show
    names = ["readme", @folder.name.to_s.downcase]
    @readme = @folder.pages.find_by("LOWER(pages.name) IN (?)", names)
  end

  def search
    within = current_user.folders.find(params[:within]) if params[:within].present?

    render json: { results: PageSearch.call(current_user, params[:q], within: within) }
  end

  def new
    @folder = current_user.folders.new

    render :form
  end

  def edit
    render :form
  end

  def create
    @folder = current_user.folders.new(folder_params)

    if @folder.save
      redirect_to @folder
    else
      render :form
    end
  end

  def update
    if @folder.update(folder_params)
      redirect_to @folder
    else
      render :form
    end
  end

  def destroy
    if @folder.destroy
      redirect_to folders_path
    else
      redirect_to @folder,
        alert: "Failed to delete folder: #{@folder.errors.full_messages.join("\n")}"
    end
  end

  private

  def set_folder
    @folder = current_user.folders.find(params[:id]) if params[:id].present?
  end

  def folder_params
    params.require(:folder).permit(
      :folder_id,
      :name,
      :tag_strings,
    )
  end
end
