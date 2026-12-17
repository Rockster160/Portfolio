module Familiar
  # A hearth tablet's copy of the enchantments it carries, and the presses it
  # acted on by itself (see Familiar::HearthOffline). Anyone who may open the
  # hearth may read and press it, as with every other hearth button.
  class HearthEnchantmentsController < ApplicationController
    before_action :authorize_user
    before_action :authorize_familiar

    def show
      render json: Familiar::HearthOffline.bundle(hearth)
    end

    # A press made on the tablet, perhaps long ago. Answered with what became
    # of it: :moved, :unchanged, :superseded (the instance moved on since), or
    # :duplicate (this press already landed).
    def press
      result = Familiar::HearthOffline.apply(
        hearth:        hearth,
        instance_name: params.require(:instance),
        button:        params.require(:button),
        choice:        params[:choice],
        at:            HearthSync.pressed_at(params),
        key:           params[:client_mutation_id],
        actor:         current_user,
      )
      render json: result
    rescue Familiar::HearthOffline::NotFound => e
      render json: { error: e.message }, status: :not_found
    rescue Familiar::HearthOffline::Refused => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    private

    def authorize_familiar
      head :forbidden unless current_user&.familiar_access?
    end

    def hearth
      @hearth ||= Conversation.accessible_hearths_for(current_user).find(params[:conversation_id])
    end
  end
end
