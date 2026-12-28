# The kitchen wall tablet: quick timers, the recipes marked for the kitchen,
# and its Home Assistant buttons, all usable without a keyboard. See KitchenBoard for
# what it holds and app/javascript/src/pages/kitchen for how it's drawn.
class KitchenController < ApplicationController
  before_action :authorize_user

  # GET /kitchen - the page, with everything it shows serialized into it so it
  # paints from its first frame and opens offline from the kept copy.
  def show
    @board = KitchenBoard.new(current_user)
  end

  # GET /kitchen/settings - the tablet's settings sheet as a page of its own,
  # for a phone or a computer. Every open kitchen screen redraws as they change.
  def manage
    @board = KitchenBoard.new(current_user)
    @manage = true
    render :show
  end

  # GET /kitchen/data - the same, for a page that's been open a while.
  def data
    render json: KitchenBoard.new(current_user).as_json
  end

  # PATCH /kitchen/settings - saved the moment a choice is tapped.
  def settings
    board = KitchenBoard.new(current_user)
    render json: board.update_settings!(
      soft_off_minutes: params[:soft_off_minutes],
      member_ids:       params.key?(:member_ids) ? Array(params[:member_ids]) : nil,
      recipe_order:     params.key?(:recipe_order) ? Array(params[:recipe_order]) : nil,
    )
  end

  # GET /kitchen/recipes - the household's recipes the kitchen could show.
  def recipe_choices
    render json: { recipes: KitchenBoard.new(current_user).recipe_choices }
  end

  # PATCH /kitchen/recipes/:id - a recipe put on the kitchen or taken off it,
  # answered with the kitchen's recipes as they now stand.
  def show_recipe
    board = KitchenBoard.new(current_user)
    board.show_recipe!(params[:id], ActiveModel::Type::Boolean.new.cast(params[:shown]))
    render json: { recipes: board.recipes }
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  # GET /kitchen/hass_entities?q= - what a button can point at, matching what
  # was typed.
  def hass_entities
    render json: { entities: KitchenBoard.new(current_user).hass_entities(params[:q]) }
  end

  # POST /kitchen/buttons and PATCH /kitchen/buttons/:id - a button. Every
  # change to the pad is answered with the whole pad, so the page redraws
  # from the saved order.
  def save_button
    board = KitchenBoard.new(current_user)
    board.save_button!(button_params, id: params[:id])
    render json: board.pad
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  def destroy_button
    board = KitchenBoard.new(current_user)
    board.remove_button!(params[:id].to_s)
    render json: board.pad
  end

  # POST /kitchen/quick_timers and PATCH /kitchen/quick_timers/:id
  def save_quick_timer
    board = KitchenBoard.new(current_user)
    board.save_quick_timer!(name: params[:name], seconds: params[:seconds], id: params[:id])
    render json: board.pad
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  def destroy_quick_timer
    board = KitchenBoard.new(current_user)
    board.remove_quick_timer!(params[:id])
    render json: board.pad
  end

  # POST /kitchen/pad/order - quick timers and buttons, dragged into one order.
  def order_pad
    board = KitchenBoard.new(current_user)
    board.order_pad!(Array(params[:keys]))
    render json: board.pad
  end

  # POST /kitchen/buttons/:id/press - a button pressed where the app can't
  # reach Home Assistant itself, run through the server's connection instead.
  def press_button
    KitchenBoard.new(current_user).press_button!(params[:id].to_s)
    head :no_content
  rescue ArgumentError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue RestClient::Exception, SocketError, SystemCallError => e
    render json: { error: "Home Assistant didn't answer (#{e.class.name.demodulize})." }, status: :bad_gateway
  end

  # POST /kitchen/sent/:key/taken - a recipe sent from a phone is on the
  # tablet now, so no other load of the page is handed it again.
  def taken
    KitchenSend.taken!(KitchenBoard.new(current_user).page, params[:key].to_s)
    head :no_content
  end

  private

  def button_params
    params.require(:button).permit(:name, :icon, :color, :entity_id, :level).to_h.symbolize_keys
  end
end
