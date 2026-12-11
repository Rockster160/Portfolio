# The person's Today briefing as one prompt they write (Familiar::BriefingPrefs).
# Saves as it's edited.
class AppBriefingController < ApplicationController
  before_action :authorize_user

  def show
    @prompt = Familiar::BriefingPrefs.prompt(current_user)
    @spells = current_user.accessible_spells.active.enabled.order(:name).reject(&:sigil?)
  end

  def update
    render json: { prompt: Familiar::BriefingPrefs.save!(current_user, prompt: params[:prompt]) }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end
end
