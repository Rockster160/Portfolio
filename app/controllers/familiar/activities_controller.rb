module Familiar
  # Everything Familiar changed, newest first, with a dispel on each call that
  # can be walked back.
  class ActivitiesController < ApplicationController
    before_action :authorize_user
    before_action :authorize_familiar

    PER_PAGE = 50

    def index
      scope = current_user.familiar_activities.includes(:conversation).recent
      scope = scope.where(conversation_id: params[:conversation_id]) if params[:conversation_id].present?
      scope = scope.where(ok: false) if params[:failed].present?
      scope = scope.where(dispelled_at: nil).where.not(reverts: []) if params[:dispellable].present?
      @activities = scope.page(params[:page]).per(PER_PAGE)
      @conversations = current_user.conversations.where(
        id: current_user.familiar_activities.select(:conversation_id),
      ).order(last_message_at: :desc)
    end

    def dispel
      activity = current_user.familiar_activities.find(params[:id])
      summary = activity.dispel!
      redirect_back fallback_location: familiar_activities_path, notice: "Dispelled: #{summary}"
    rescue Dispel::Blocked => e
      redirect_back fallback_location: familiar_activities_path, alert: e.message
    rescue StandardError => e
      redirect_back fallback_location: familiar_activities_path, alert: "Couldn't dispel that: #{e.message}"
    end

    private

    def authorize_familiar
      head :forbidden unless current_user&.familiar_access?
    end
  end
end
