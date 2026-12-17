class TimerFireWorker
  include Sidekiq::Worker

  sidekiq_options retry: 3, queue: :default

  def perform(timer_id)
    timer = Timer.unscoped.find_by(id: timer_id)
    return unless timer && timer.archived_at.nil? && timer.end_at
    return if timer.fired_at.present?

    drift_ms = ((timer.end_at - Time.current) * 1000).to_i
    if drift_ms > 1000
      new_jid = self.class.perform_at(timer.end_at, timer.id)
      timer.update_columns(fire_jid: new_jid, fire_scheduled_for: timer.end_at)
      return
    end

    # False when the tablet that rang it already reported its end
    # (Familiar::TimersController#ended): what it ends with has been done.
    return unless timer.fire_and_maybe_repeat!

    # Let the familiar speak up when one of ITS timers fires (no-op for every other
    # timer). Kept out of the model so the generic Timer stack stays
    # familiar-agnostic; on_fired guards + rescues internally.
    Familiar::Timers.on_fired(timer)
  end
end
