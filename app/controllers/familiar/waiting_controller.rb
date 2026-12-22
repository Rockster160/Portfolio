module Familiar
  # The questions still waiting on an answer (Familiar::Waiting). The header asks
  # for the count alone; the screen it opens asks for the cards as well.
  class WaitingController < ApplicationController
    before_action :authorize_user
    before_action :authorize_familiar

    def index
      return render(json: { count: Familiar::Waiting.count(current_user) }) if params[:count_only].present?

      items = Familiar::Waiting.wire(current_user)
      render json: { count: items.size, items: items }
    end

    private

    def authorize_familiar
      head :forbidden unless current_user&.familiar_access?
    end
  end
end
