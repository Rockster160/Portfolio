# What the person's Today briefing carries: its built-in parts and their own
# prompt (Buddy::BriefingPrefs). Saves as it's edited.
class AppBriefingController < ApplicationController
  before_action :authorize_user

  def show
    @prefs = Buddy::BriefingPrefs
    @tasks = current_user.accessible_tasks.active.enabled.order(:name).reject(&:function?)
  end

  def update
    parts = params[:parts].respond_to?(:permit!) ? params[:parts].permit!.to_h : nil
    Buddy::BriefingPrefs.save!(current_user, prompt: params[:prompt], parts: parts)
    render json: saved
  rescue ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  private

  def saved
    {
      prompt: Buddy::BriefingPrefs.prompt(current_user),
      parts:  Buddy::BriefingPrefs::PARTS.keys.index_with { |part| Buddy::BriefingPrefs.on?(current_user, part) },
    }
  end
end
