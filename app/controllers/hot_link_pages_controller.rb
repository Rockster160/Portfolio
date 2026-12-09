# A page of hot links standing on its own, drawn the way the watch draws them,
# and the pages' names as the Hot links page makes and changes them.
class HotLinkPagesController < ApplicationController
  before_action :authorize_user
  before_action :set_page, only: [:show, :press]
  # Each press opens its own interaction in the processor, named by its link.
  skip_around_action :open_interaction, only: [:press]

  # The page carries its own styles and script and nothing else, so it opens
  # fast on a weak signal. Its refresh asks for the same data as JSON.
  def show
    @data = page_data
    respond_to do |format|
      format.html { render layout: false }
      format.json { render json: @data }
    end
  end

  # A press, the same item the watch queues. It can arrive more than once
  # after a lost reply, and its id makes the second one do nothing.
  def press
    raise ArgumentError, "an id is required" if params[:uuid].blank?
    unless AppDevices::HotLinkPages::PRESS_KINDS.map(&:to_s).include?(params[:kind].to_s)
      raise ArgumentError, "unknown kind #{params[:kind]}"
    end

    submission, duplicate = AppDevices::SubmissionProcessor.call(
      user:   current_user,
      params: press_params,
    )
    render json: submission.serialize(duplicate: duplicate)
  rescue ArgumentError => e
    render json: { status: :failed, error: e.message }, status: :unprocessable_entity
  end

  def create
    page = AppDevices::HotLinkPages.create!(current_user, params[:name])
    render json: {
      page:   page,
      places: AppDevices::HotLinkPages.places(current_user),
      html:   render_to_string(
        partial: "app_hot_links/page",
        formats: [:html],
        locals:  { page: page, ids: [] },
      ),
    }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  def update
    page = AppDevices::HotLinkPages.rename!(current_user, params[:id], params[:name])
    render json: { page: page, path: hot_link_page_path(AppDevices::HotLinkPages.slug_for(page)) }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  def destroy
    AppDevices::HotLinkPages.destroy!(current_user, params[:id])
    head :no_content
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  private

  # Everything the page's script draws from, refetched whole by its refresh.
  # Only the icons its links use are named, each an image the browser keeps.
  def page_data
    view = AppDevices::HotLinkPages.view(current_user, @page)
    slug = AppDevices::HotLinkPages.slug_for(@page)
    icons = view[:library].pluck("icon") + [:"bolt.fill"]
    icons = icons.map(&:to_s).uniq.select { |icon| AppDevices::HotLinks::SYMBOLS.key?(icon) }
    view.merge(
      icons:       icons.index_with { |icon| helpers.asset_path("hot_link_symbols/#{icon}.png") },
      press:       press_hot_link_page_path(slug),
      state:       hot_link_page_path(slug, format: :json),
      settings:    app_hot_links_path,
      csrf:        form_authenticity_token,
      undo_window: AppDevices::EventLog::UNDO_WINDOW.to_i,
    )
  end

  def set_page
    @page = AppDevices::HotLinkPages.find(current_user, params[:id])
    head(:not_found) if @page.nil?
  end

  def press_params
    {
      id:         params[:uuid],
      kind:       params[:kind],
      key:        params[:key],
      text:       params[:text],
      data:       params[:data].respond_to?(:permit!) ? params[:data].permit!.to_h : {},
      pressed_at: params[:pressed_at],
      wait:       params[:wait],
      timezone:   params[:timezone],
      source:     :hot_link_page,
      page:       @page["name"],
    }
  end
end
