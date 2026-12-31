# A trainer board's plan: numbered days in sections, each pointing at one of
# the board's workouts (app/javascript/src/pages/trainer/plan_rules.js). The
# board does its own ticking on the phone; this reads the plan and ticks a day
# from the server the same way, for Familiar.
class TrainerPlan
  # How much of a day was done, to the minutes it logs. Nil is however long
  # the workout runs, and a rested day logs nothing.
  LEVELS = {
    full:   nil,
    ten:    10,
    five:   5,
    rested: 0,
  }.freeze

  Day = Struct.new(:id, :number, :section, :workout, :done, keyword_init: true) {
    def name
      workout["name"].to_s
    end

    def done?
      done.present?
    end
  }

  attr_reader :board

  def initialize(board)
    @board = board
  end

  # The person's boards that have a plan, the one used last first.
  def self.boards(user)
    boards = user.quest_boards.trainer.order(updated_at: :desc)
    boards.select { |board| new(board).days.any? }
  end

  def days
    workouts = list(board.data["workouts"]).index_by { |workout| workout["id"] }
    plan_days = list(plan["sections"]).flat_map { |section|
      list(section["days"]).map { |day| [section, day] }
    }
    plan_days.each_with_index.map { |(section, day), index|
      Day.new(
        id:      day["id"],
        number:  index + 1,
        section: section["name"].to_s,
        workout: workouts[day["workout"]] || {},
        done:    done[day["id"]],
      )
    }
  end

  def day(number)
    days.find { |day| day.number == number.to_i }
  end

  # The first day after the furthest one done, so a skipped day never holds
  # the plan back, then any that were skipped.
  def next_day
    all = days
    furthest = all.rindex(&:done?) || -1
    all[(furthest + 1)..].first || all.find { |day| !day.done? }
  end

  # The day the plan is on: the one ticked last today, else the next to do.
  def current_day(at: Time.current)
    today = board.game_day(at).iso8601
    ticked = days.select { |day| day.done? && day.done["date"] == today }
    ticked.max_by { |day| day.done["at"].to_i } || next_day
  end

  def mark!(day_id, level: :full)
    now = Time.current
    event = nil
    finish = nil
    board.with_lock {
      day = days.find { |candidate| candidate.id == day_id }
      raise "that day isn't in the plan anymore" if day.nil?
      raise "day #{day.number} is already done" if day.done?

      if level.to_sym != :rested && day.workout.present?
        session = session_for(day.workout, now)
        standing = finish_of(session)
        finish, event = finish!(session, day.workout, now, LEVELS.fetch(level.to_sym)) if standing.nil?
      end
      (plan["done"] ||= {})[day_id] = {
        at:     milliseconds(now),
        date:   board.game_day(now).iso8601,
        level:  level,
        finish: (finish || standing)&.dig("id"),
      }.deep_stringify_keys
      board.save_from_server!
    }
    notify(finish, event)
    event
  end

  # Takes a tick back, with the finish it made. The event that finish logged
  # is the caller's to remove.
  def unmark!(day_id)
    board.with_lock {
      record = done.delete(day_id)
      raise "it's already not done" if record.nil?

      standing = done.values.any? { |other| other["finish"].present? && other["finish"] == record["finish"] }
      undo_finish(record["finish"]) unless standing
      board.save_from_server!
    }
  end

  private

  def plan
    board.data["plan"].is_a?(Hash) ? board.data["plan"] : {}
  end

  def done
    plan["done"].is_a?(Hash) ? plan["done"] : {}
  end

  def list(value)
    Array.wrap(value).grep(Hash)
  end

  def milliseconds(time)
    (time.to_f * 1000).round
  end

  def new_id(prefix)
    "#{prefix}#{SecureRandom.hex(4)}"
  end

  def session_for(workout, now)
    date = board.game_day(now).iso8601
    sessions = (board.data["sessions"] ||= [])
    session = sessions.find { |candidate| candidate["workout"] == workout["id"] && candidate["date"] == date }
    return session if session

    session = {
      id:        new_id("s"),
      workout:   workout["id"],
      name:      workout["name"],
      date:      date,
      startedAt: nil,
      weights:   {},
      done:      {},
      finishes:  [],
    }.deep_stringify_keys
    sessions << session
    session
  end

  def finish_of(session)
    last = session["finishes"].to_a.last
    last unless last.nil? || last["undone"]
  end

  # The finish the phone would have made, its hooks marked sent since they're
  # run here.
  def finish!(session, workout, now, minutes)
    sets = session["done"].to_h.values.flatten.compact.size
    started = session["startedAt"]
    minutes ||= [((milliseconds(now) - started) / 60_000.0).round, 1].max if started
    minutes ||= workout["minutes"]
    log = { "event" => true, "name" => "Workout" }.merge(board.data.dig("settings", "log").to_h)
    log = {} if workout["log"] == false
    began = started ? Time.zone.at(started / 1000.0) : now - minutes.to_f.minutes
    event = log_event(log["name"].presence || "Workout", workout, began, minutes, sets) if log["event"]
    hooks = []
    hooks << { kind: :event, name: event.name, eventId: event.id, state: :sent } if event
    if log["invoke"].present?
      data = { workout: workout["name"], minutes: minutes, sets: sets, action: :finish }
      hooks << { kind: :invocation, invoke: log["invoke"], data: data, state: :sent }
    end
    finish = {
      id:      new_id("f"),
      at:      milliseconds(now),
      minutes: minutes,
      sets:    sets,
      total:   list(workout["exercises"]).sum { |exercise| [exercise["sets"].to_i, 1].max },
      summary: "",
      hooks:   hooks,
    }.deep_stringify_keys
    session["finishes"] << finish
    [finish, event]
  end

  def log_event(name, workout, began, minutes, sets)
    data = { source: :trainer, Duration: minutes, Sets: sets.nonzero? }.compact
    board.user.action_events.create!(name: name, notes: workout["name"], timestamp: began, data: data)
  end

  def notify(finish, event)
    user = board.user
    ::ActionEventNotifier.notify(user, event, :added, auth: :familiar, auth_id: user.id) if event
    list(finish&.dig("hooks")).select { |hook| hook["kind"] == "invocation" }.each { |hook|
      scope, data = ::Arcana::InvokeString.parse(hook["invoke"])
      next if scope.blank?

      ::Arcana.invoke(user, scope, hook["data"].deep_merge(data), auth: :familiar, auth_id: user.id)
    }
  end

  def undo_finish(finish_id)
    return if finish_id.blank?

    finishes = list(board.data["sessions"]).flat_map { |session| list(session["finishes"]) }
    finish = finishes.find { |candidate| candidate["id"] == finish_id }
    return if finish.nil?

    finish["undone"] = true
    list(finish["hooks"]).each { |hook| hook["state"] = "reversed" }
  end
end
