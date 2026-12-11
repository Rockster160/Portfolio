# Sweeps due FamiliarReminders every minute (sidekiq-cron). Idempotent -
# FamiliarReminder#pending scope excludes already-fired rows, and
# Familiar::ReminderFirer.fire! double-checks the flags before firing so
# an accidental double-run just no-ops.
class FamiliarReminderWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 3

  def perform
    now = Time.current
    FamiliarReminder.due(now).find_each { |reminder|
      Familiar::ReminderFirer.fire!(reminder)
    }
  end
end
