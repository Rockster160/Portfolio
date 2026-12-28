class AgendaNotificationSettingsController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_agenda

  def update
    setting = AgendaNotificationSetting.find_or_initialize_by(user: current_user, agenda: @agenda)
    setting.assign_attributes(setting_params)
    if setting.save
      summary = helpers.agenda_notify_summary(@agenda, setting)
      render json: setting.serialize_for_client.merge(summary: summary)
    else
      render json: { errors: setting.errors.full_messages }, status: :unprocessable_entity
    end
  end

  private

  # Per-user pref, so anyone with view access can configure their own.
  def set_agenda
    @agenda = current_user.accessible_agendas.find_by(id: params[:agenda_id]) ||
              current_user.accessible_agendas.by_param(params[:agenda_id]).first
    raise ActionController::RoutingError, "Not Found" if @agenda.blank?
  end

  def setting_params
    params.require(:agenda_notification_setting).permit(*AgendaNotificationSetting::ATTRIBUTES)
  end
end
