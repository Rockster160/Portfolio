# Buddy cancelling a Google-synced agenda item (edit_agenda_item with
# `cancelled`): cancelled on Google the way the agenda page's delete does it,
# then cancelled here. Cancelling is the one change to such an item Buddy
# makes; moving or renaming one is done in the app.
module Buddy::AgendaGoogleCancel
  module_function

  OTHER_CHANGES = %i[title at leave_at duration location arrive_early calendar kind].freeze

  def check!(payload, item)
    changes = OTHER_CHANGES.select { |key| payload[key].present? }
    if payload[:cancelled].to_s != "true" || changes.any?
      raise "#{item.name} is on a Google-synced calendar: it can be cancelled from here, but any other " \
            "change to it is made in the app"
    end
    return unless payload[:series].to_s == "true" && item.agenda_schedule_id.present?

    raise "#{item.name} repeats on a Google-synced calendar: one date of it can be cancelled from here, " \
          "but the whole series is ended in the app"
  end

  # Under the lock the Google sync takes, so a sync running right now can't
  # write the item back over the cancel.
  def mirror!(item)
    agenda = item.agenda
    result = Agenda.with_advisory_lock_result("gcal_sync:agenda:#{agenda.id}", 30) {
      ::GoogleCalendar::Mirror.cancel!(item)
    }
    raise "Google Calendar is busy syncing right now - try again in a moment" unless result.lock_was_acquired?

    ::Undo::Devices.one_way(:google_calendar, "the cancellation on Google Calendar")
  rescue ::GoogleCalendar::Mirror::Failed => e
    raise e.message
  end
end
