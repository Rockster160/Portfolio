class AddNotifyAnswersToAgendaNotificationSettings < ActiveRecord::Migration[8.0]
  def change
    add_column :agenda_notification_settings, :notify_answers, :boolean, default: true, null: false
  end
end
