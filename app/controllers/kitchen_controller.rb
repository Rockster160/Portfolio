# The kitchen wall tablet: quick timers, the recipes marked for the kitchen,
# and the kitchen lights, all usable without a keyboard. See KitchenBoard for
# what it holds and app/javascript/src/pages/kitchen for how it's drawn.
class KitchenController < ApplicationController
  before_action :authorize_user

  # GET /kitchen - the page, with everything it shows serialized into it so it
  # paints from its first frame and opens offline from the kept copy.
  def show
    @board = KitchenBoard.new(current_user)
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
      lights:           params.key?(:lights) ? Array(params[:lights]) : nil,
    )
  end

  # GET /kitchen/hass_entities - the lights the settings sheet can offer.
  def hass_entities
    render json: { entities: KitchenBoard.new(current_user).hass_entities }
  end

  # POST /kitchen/sent/:key/taken - a recipe sent from a phone is on the
  # tablet now, so no other load of the page is handed it again.
  def taken
    KitchenSend.taken!(KitchenBoard.new(current_user).page, params[:key].to_s)
    head :no_content
  end
end
