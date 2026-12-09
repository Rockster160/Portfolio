# The person's Today briefing as one prompt they write (Buddy::BriefingPrefs).
# Saves as it's edited.
class AppBriefingController < ApplicationController
  before_action :authorize_user

  def show
    @prompt = Buddy::BriefingPrefs.prompt(current_user)
    @tasks = current_user.accessible_tasks.active.enabled.order(:name).reject(&:function?)
  end

  def update
    render json: { prompt: Buddy::BriefingPrefs.save!(current_user, prompt: params[:prompt]) }
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end
end
