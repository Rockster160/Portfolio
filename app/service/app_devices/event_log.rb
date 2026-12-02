module AppDevices
  # A hot link that logs an event, and the hold that takes it back.
  #
  # A log is filed at the moment it was pressed, however late it arrives. Taking
  # one back removes the newest log of that name from the few minutes before the
  # hold, so a stray press can be undone and an old log never is. A press and
  # its undo can land out of order once both have waited for signal: an undo
  # that found nothing is kept, and the log it was meant for is dropped when it
  # arrives.
  module EventLog
    module_function

    UNDO_WINDOW = 5.minutes
    # How far back the watch shows a log's time, as far as it shows a press's.
    SHOWN_FOR = 24.hours

    def log!(user, name:, notes:, at:)
      name = name.to_s.strip
      raise ArgumentError, "a log needs a name" if name.blank?
      return "#{name} was taken back before it arrived" if taken_back_early?(user, name, at)

      event = ::ActionEvent.create!(user: user, name: name, notes: notes.presence, timestamp: at)
      ::ActionEventNotifier.notify(user, event, :added, auth: :trigger, auth_id: user.id)
      "Logged #{name}"
    end

    def take_back!(user, name:, at:)
      name = name.to_s.strip
      event = named(user, name).where(timestamp: (at - UNDO_WINDOW)..at).order(timestamp: :desc).first
      if event.nil?
        minutes = UNDO_WINDOW.in_minutes.to_i
        raise ArgumentError, "There's no #{name} from the #{minutes} minutes before to take back"
      end

      event.destroy!
      ::ActionEventNotifier.notify(user, event, :removed, auth: :trigger, auth_id: user.id)
      ::RecentEventsBroadcast.call if user.me?
      "Took back #{name}"
    end

    # The newest time each name was logged in the last day, nil for one that wasn't.
    def latest(user, names)
      names = Array(names).map { |name| name.to_s.strip }.compact_blank.uniq
      found = named(user, names).where(timestamp: SHOWN_FOR.ago..).group("LOWER(name)").maximum(:timestamp)
      names.index_with { |name| found[name.downcase] }
    end

    def named(user, names)
      user.action_events.where("LOWER(name) IN (?)", Array(names).map(&:downcase))
    end

    # An undo that arrived first and found nothing, pressed within the window
    # after this log, is spent on it.
    def taken_back_early?(user, name, at)
      undo = user.app_device_submissions.where(kind: :unlog, status: :failed)
      undo = undo.where("LOWER(key) = ?", name.downcase).where(pressed_at: at..(at + UNDO_WINDOW))
      undo = undo.order(:pressed_at).first
      return false if undo.nil?

      undo.update!(status: :processed, error: nil, response: "Took back #{name}")
      true
    end
  end
end
