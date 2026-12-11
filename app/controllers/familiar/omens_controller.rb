module Familiar
  # The pinned outstanding strip: what is still standing open, and letting go of
  # one.
  #
  # Dismissing is not resolving and the two must not blur together. Nobody
  # checked the condition here — the person said stop asking. What it buys is
  # the KEY: while an omen stands open it owns its key, so every later
  # occurrence lands on the same buried bubble rather than announcing itself.
  # Without a way out, one ignored omen silently eats every one after it.
  class OmensController < ApplicationController
    before_action :authorize_user
    before_action :authorize_owner

    def index
      render json: { omens: Familiar::Omens.outstanding_wire(current_user) }
    end

    # A row that does something when tapped rather than going to its bubble:
    # the mic one asks again how to listen to the call (Familiar::CallAsk).
    def act
      omen = Omen.status_open.where(user_id: current_user.id).find_by(id: params[:id])
      return head(:not_found) if omen.nil?
      return head(:unprocessable_entity) unless omen.metadata.to_h["action"] == Familiar::CallAsk::ACTION

      message = Familiar::CallAsk.ask_again!(omen)
      return head(:gone) if message.nil?

      render json: { message_id: message.id, conversation_id: message.conversation_id }
    end

    def dismiss
      omen = Familiar::Omens.dismiss!(user: current_user, id: params[:id])
      return head(:not_found) if omen.nil?

      render json: { omens: Familiar::Omens.outstanding_wire(current_user) }
    end

    private

    def authorize_owner
      head :forbidden unless current_user&.familiar_access?
    end
  end
end
