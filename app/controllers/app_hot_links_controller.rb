# The person's hot links: one library for every phone, and which of them each
# place shows.
class AppHotLinksController < ApplicationController
  before_action :authorize_user

  def show
    @hot_links = Array(current_user.hot_links)
    @places = AppDevices::HotLinkPlaces.picked(current_user)
    @pages = AppDevices::HotLinkPages.all(current_user)
    @page_places = AppDevices::HotLinkPages.places(current_user)
    @catalog = {
      tasks:    current_user.accessible_tasks.active.enabled.order(:name).reject(&:function?),
      routines: current_user.buddy_routines.where(enabled: true).order(:position),
      lists:    current_user.lists.order(:name),
    }
  end

  # The page saves as it's edited, so the reply is the saved list, each link
  # with the id a new one was given. A refusal leaves what was typed in place.
  def update
    links = params[:hot_links].respond_to?(:permit!) ? params[:hot_links].permit!.to_h.values : []
    AppDevices::HotLinks.save!(current_user, links, keep_instead: true)
    render json: {
      hot_links: current_user.hot_links,
      places:    all_places,
    }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  # One place's links, in order, saved as they're picked. A page is a place
  # named by its id.
  def places
    if AppDevices::HotLinkPlaces::PLACES.key?(params[:place].to_s.to_sym)
      AppDevices::HotLinkPlaces.save!(current_user, params[:place], params[:ids])
    else
      AppDevices::HotLinkPages.save_links!(current_user, params[:place], params[:ids])
    end
    render json: { places: all_places }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  # What one place shows or runs in place of what it can't, picked in that
  # place's own list.
  def instead
    swap = params[:instead].respond_to?(:permit!) ? params[:instead].permit!.to_h : {}
    AppDevices::HotLinks.replace!(current_user, params[:id], params[:place], swap)
    render json: { hot_links: current_user.hot_links, places: all_places }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  private

  def all_places
    AppDevices::HotLinkPlaces.picked(current_user).merge(AppDevices::HotLinkPages.places(current_user))
  end
end
