module StateMachines
  # Every change to an instance goes through here, in one shape:
  #
  #   1. lock the row and make the change (an event's routes, a value, a timer)
  #   2. work out every check again from the new states
  #   3. arm, re-arm, fire or cancel each timer to match
  #   4. keep ONE scheduled wake-up at the next moment anything is due
  #   5. save, then fire the `state-machine` triggers: offs, ons, timers
  #   6. once the whole chain is done, fire `changed` from the final state
  #
  # Everything is recomputed from the stored states each time rather than
  # tracked change by change, so a missed update is put right by the next one.
  # The triggers run inline (Jil.trigger is synchronous), so whatever the
  # listening tasks do has finished before the call that made the change
  # returns. `changed` rides Jil::RefreshCoalescer's end-of-chain flush, which
  # is why it always reads the final state.
  class Engine
    MAX_DEPTH = 15
    DEPTH_KEY = :state_machines_depth

    attr_reader :object

    def self.create!(user, klass, name, states: {}, since: {}, values: {}, definition: {})
      object = ::JilObject.create!(
        user: user, jil_class: klass, name: name, definition: definition, data: {},
      )
      new(object).start!(states: states, since: since, values: values)
      object.reload
    end

    def initialize(object)
      @object = object
      @user = object.user
    end

    def spec
      @spec ||= @object.spec
    end

    # Puts every machine in its first state, or the one given, as of `since`.
    # Settling marks timers already past as done instead of firing them, so
    # bringing an instance up never sets off a run of stale alerts.
    def start!(states: {}, since: {}, values: {})
      states = states.to_h.stringify_keys
      since = since.to_h.stringify_keys
      change(settle: true) {
        spec.machines.each { |machine|
          name = machine["name"]
          state = states[name].presence&.to_s || spec.start_state(name)
          unless machine["states"].any? { |item| item["name"] == state }
            raise Error, "`#{state}` is not one of #{name}'s states"
          end

          set_state(name, state, at: parse(since[name]) || @now)
        }
        values.each { |name, raw| write_value(name.to_s, raw) }
        true
      }
    end

    # Sends an event. True when anything moved; false when no route starts
    # from where the machines are, or the event is cooling down.
    def fire!(event_name)
      event = spec.event(event_name)
      raise Error, "#{@object.class_name} has no event `#{event_name}`" if event.nil?

      change {
        next false if cooling?(event)

        moved = apply_routes(event)
        @data["cooldowns"][event["name"]] = iso(@now) if moved && event["cooldown"]
        moved
      }
    end

    # Puts a machine in a state whatever the routes say - a correction.
    def force!(machine_name, state)
      machine = spec.machine(machine_name)
      raise Error, "#{@object.class_name} has no machine `#{machine_name}`" if machine.nil?
      unless machine["states"].any? { |item| item["name"] == state.to_s }
        raise Error, "`#{state}` is not one of #{machine_name}'s states"
      end

      change {
        set_state(machine_name.to_s, state.to_s, event: "force")
        true
      }
    end

    def set_value!(name, raw)
      raise Error, "#{@object.class_name} has no value `#{name}`" if spec.value(name).nil?

      change {
        write_value(name.to_s, raw)
        true
      }
    end

    def reset_value!(name)
      raise Error, "#{@object.class_name} has no value `#{name}`" if spec.value(name).nil?

      change { !@data["values"].delete(name.to_s).nil? }
    end

    def set_timer!(name, time)
      time = parse(time)
      return false if time.nil?

      timer_change(name) { |record|
        record.merge!("override" => iso(time)).except!("skipped", "waiting")
      }
    end

    def move_timer!(name, seconds)
      timer_change(name) { |record|
        due = parse(record["due"])
        next false if due.nil?

        record["override"] = iso(due + seconds.to_i)
        record.delete("waiting")
      }
    end

    # The next time this timer would come due is passed over. A timer that
    # isn't running yet passes over its first time once it is.
    def skip_timer!(name)
      timer = spec.timer(name)
      raise Error, "#{@object.class_name} has no timer `#{name}`" if timer.nil?

      change {
        record = @data["timers"][name.to_s]
        if record.nil?
          @data["skip_next"][name.to_s] = @data["skip_next"][name.to_s].to_i + 1
        elsif spec.value(timer.dig("at", "from"))&.dig("type") == "schedule"
          record["skip"] = record["skip"].to_i + 1
          record.except!("override", "fired_at", "at", "waiting")
        else
          record["skipped"] = true
        end
        true
      }
    end

    # Measures the timer from now, as if what it waits on had just begun.
    def restart_timer!(name)
      timer_change(name) { |record|
        record.except!("fired_at", "override", "skip", "skipped", "waiting", "at")
        record["restarted_at"] = iso(@now)
      }
    end

    # Looks again with nothing changed: a timer or `held for` moment has come,
    # or an instance a check reads has moved.
    def refresh!
      change { nil }
    end

    def destroy!
      ::ScheduledTrigger.where(id: @object.data.dig("wake", "id")).not_started.destroy_all
      @object.destroy!
    end

    # -- Reading -----------------------------------------------------------

    def state(machine_name)
      @object.data.dig("states", machine_name.to_s, "state")
    end

    def since(machine_name)
      parse(@object.data.dig("states", machine_name.to_s, "since"))
    end

    # A state's or a check's name, true while it holds.
    def holds?(name)
      name = name.to_s
      if spec.state?(name)
        state(spec.machine_of(name)) == name
      else
        @object.data.dig("checks", name, "value") == true
      end
    end

    def value(name)
      definition = spec.value(name)
      return nil if definition.nil?

      values = @object.data["values"] || {}
      values.key?(name.to_s) ? values[name.to_s] : definition["default"]
    end

    # The value as a Jil line gets it: a duration in minutes, a date as a time.
    def jil_value(name)
      raw = value(name)
      case spec.value(name)&.dig("type")
      when "duration" then Duration.minutes(raw)
      when "date" then parse(raw)
      when "schedule" then Array.wrap(raw)
      else raw
      end
    end

    # When the timer next comes due; once a one-time timer has gone off, when
    # it did, for as long as it is still running. Nothing when it isn't.
    def timer_due(name)
      record = @object.data.dig("timers", name.to_s)
      return nil if record.nil? || record["skipped"]

      parse(record["due"]) || parse(record["at"])
    end

    # Everything a page needs to draw the instance as it stands.
    def view
      data = @object.data
      {
        name:     @object.name,
        class:    @object.class_name,
        machines: spec.machines.map { |machine|
          record = data.dig("states", machine["name"]) || {}
          {
            name:  machine["name"],
            state: record["state"],
            since: record["since"],
            from:  record["from"],
            event: record["event"],
          }
        },
        checks:   spec.checks.map { |check|
          record = data.dig("checks", check["name"]) || {}
          { name: check["name"], value: record["value"] == true, since: record["since"] }
        },
        timers:   spec.timers.map { |timer|
          record = data.dig("timers", timer["name"])
          {
            name:     timer["name"],
            armed:    record.present?,
            due:      record&.dig("due"),
            waiting:  record&.dig("waiting") == true,
            fired_at: record&.dig("fired_at"),
            skipped:  record&.dig("skipped") == true,
          }
        },
        values:   spec.values.map { |item|
          stored = (data["values"] || {}).key?(item["name"])
          {
            name:    item["name"],
            type:    item["type"],
            value:   value(item["name"]),
            default: item["default"],
            changed: stored,
          }
        },
        events:   spec.events.map { |event|
          { name: event["name"], ready: event["routes"].any? { |route| route_ready?(route, data) } }
        },
      }
    end

    def changed_payload
      snapshot(@object.data).merge(
        "instance" => @object.name, "class" => @object.class_name,
        "changed" => true
      )
    end

    private

    def change(settle: false, &block)
      depth = ::Thread.current[DEPTH_KEY].to_i
      if depth >= MAX_DEPTH
        raise Error,
          "State machines kept setting each other off at #{@object.name}"
      end

      ::Thread.current[DEPTH_KEY] = depth + 1
      ::Time.use_zone(@user.timezone) {
        ::Jil::RefreshCoalescer.coalesce { run_change(settle, &block) }
      }
    ensure
      ::Thread.current[DEPTH_KEY] = depth
    end

    def run_change(settle)
      result = nil
      @transitions = []
      @timer_fires = []
      @followups = []
      moved = false
      changed = false

      @object.with_lock {
        @now = ::Time.current
        @spec = nil
        @data = blank_data.deep_merge(@object.data.deep_dup)
        before = @data.deep_dup
        result = yield
        @others = load_others
        recompute_checks(settle)
        sync_timers(settle)
        plan_wake
        collect_transitions(before)
        moved = before["states"] != @data["states"] || check_values(before) != check_values(@data)
        changed = before != @data
        @object.update!(data: @data) if changed
      }

      unless settle
        emit_transitions
        emit_timers
        register_changed if changed
      end
      refresh_watchers if moved
      @followups.each { |event| self.class.new(@object.reload).fire!(event) }
      result
    end

    def timer_change(name)
      raise Error, "#{@object.class_name} has no timer `#{name}`" if spec.timer(name).nil?

      change {
        record = @data["timers"][name.to_s]
        next false if record.nil?

        yield(record) != false
      }
    end

    def blank_data
      {
        "states"    => {},
        "checks"    => {},
        "values"    => {},
        "timers"    => {},
        "cooldowns" => {},
        "skip_next" => {},
        "wake"      => {},
      }
    end

    # -- Making the change ---------------------------------------------------

    def set_state(machine_name, to, event: nil, at: @now)
      current = @data.dig("states", machine_name)
      @data["states"][machine_name] = {
        "state" => to,
        "since" => iso(at),
        "entry" => ::SecureRandom.hex(4),
        "from"  => current&.dig("state"),
        "event" => event,
      }.compact
    end

    def apply_routes(event)
      moved = false
      event["routes"].group_by { |route| route["machine"] }.each { |machine_name, routes|
        current = @data.dig("states", machine_name, "state")
        route = routes.find { |item| item["from"] == current } || routes.find { |item|
          item["from"] == "*"
        }
        next if route.nil?

        set_state(machine_name, route["to"], event: event["name"])
        moved = true
      }
      moved
    end

    def cooling?(event)
      last = parse(@data.dig("cooldowns", event["name"]))
      event["cooldown"].present? && last.present? && last + event["cooldown"] > @now
    end

    def write_value(name, raw)
      type = spec.value(name)&.dig("type")
      raise Error, "#{@object.class_name} has no value `#{name}`" if type.nil?

      @data["values"][name] = (
        if type == "duration"
          Duration.typed(raw)
        else
          Definition.cast_value(type, raw)
        end
      )
    end

    # -- Checks --------------------------------------------------------------

    def load_others
      names = spec.watched_instances.map(&:downcase)
      return {} if names.empty?

      ::JilObject.where(user_id: @user.id).where(
        "lower(name) IN (?)",
        names,
      ).includes(:jil_class).index_by { |other|
        other.name.downcase
      }
    end

    def recompute_checks(settle)
      @held_moments = []
      spec.ordered_checks.each { |check|
        value = evaluate(check)
        record = @data["checks"][check["name"]]
        next if record && record["value"] == value

        since = settle && record.nil? && value ? settled_since(check) : @now
        @data["checks"][check["name"]] = { "value" => value, "since" => iso(since) }
      }
      (@data["checks"].keys - spec.checks.pluck("name")).each { |name|
        @data["checks"].delete(name)
      }
    end

    def evaluate(check)
      results = check["parts"].map { |part| part_true?(part) }
      check["mode"] == "any" ? results.any? : results.all?
    end

    def part_true?(part)
      value, since = part_value(part)
      value &&= held?(since, part["held"])
      part["not"] ? !value : value
    end

    def part_value(part)
      if part["instance"].present?
        other = @others[part["instance"].downcase]
        return [false, nil] if other.nil?

        record = (
          if part["is"].present?
            other.data.dig("states", other.spec.machine_of(part["is"]).to_s)
          else
            other.data.dig("checks", part["check"])
          end
        )
        value = part["is"].present? ? record&.dig("state") == part["is"] : record&.dig("value") == true
        [value, record&.dig("since")]
      elsif part["is"].present?
        record = @data.dig("states", spec.machine_of(part["is"]).to_s)
        [record&.dig("state") == part["is"], record&.dig("since")]
      else
        record = @data.dig("checks", part["check"])
        [record&.dig("value") == true, record&.dig("since")]
      end
    end

    # A `held for` part is true once its moment has come; until then the
    # moment is remembered, so the wake-up lands on it.
    def held?(since, held)
      return true if held.nil?

      started = parse(since)
      return false if started.nil?

      moment = started + held
      return true if moment <= @now + Clock::EARLY

      @held_moments << moment
      false
    end

    # When a check first comes up true on an instance being brought up, it has
    # been true since its parts were - not since this moment.
    def settled_since(check)
      times = check["parts"].filter_map { |part|
        value, since = part_value(part)
        next if part["not"] || !value

        started = parse(since)
        started && part["held"] ? started + part["held"] : started
      }
      return @now if times.empty?

      check["mode"] == "any" ? times.min : times.max
    end

    def check_values(data)
      (data["checks"] || {}).transform_values { |record| record["value"] }
    end

    # -- Timers --------------------------------------------------------------

    def sync_timers(settle)
      values = effective_values
      clock = Clock.new(spec, @data, values: values, now: @now)
      spec.ordered_timers.each { |timer|
        name = timer["name"]
        armed_at, arming = arming_of(timer)
        if arming.nil?
          @data["timers"].delete(name)
          next
        end

        record = @data["timers"][name]
        from = timer.dig("at", "from")
        anchor_at = (
          if spec.timer(from)
            @data.dig("timers", from, "at")
          elsif spec.value(from)&.dig("type") == "date"
            values[from]
          end
        )
        # A timer measured from another timer or a date starts over when that
        # moves: a ring for a skipped nap stops, and a potty timer measured
        # from the last trip through the door begins again with the next one.
        if record.nil? || record["arming"] != arming || record["anchor_at"] != anchor_at
          record = { "arming" => arming, "anchor_at" => anchor_at }.compact
          skips = @data["skip_next"].delete(name).to_i
          record["skip"] = skips if skips.positive?
        end
        @data["timers"][name] = record
        advance(timer, record, clock, armed_at, settle)
      }
      (@data["timers"].keys - spec.timers.pluck("name")).each { |name|
        @data["timers"].delete(name)
      }
    end

    # Fires the timer if it has come due, then leaves `due` on the next time.
    #
    # Settling (bringing an instance up) fires nothing and sends nothing: a
    # time already past on a schedule moves on to the next slot, and any other
    # past time counts as done. Waiting on "only when" is the one exception -
    # that is still to come, not already past.
    def advance(timer, record, clock, armed_at, settle)
      10.times {
        record.delete("waiting")
        due = clock.due(timer, record, armed_at)
        record["at"] = iso(due) if record["fired_at"].blank?
        record["due"] = iso(due)
        record.compact!
        return if due.nil? || !clock.arrived?(due)

        unless holds_now?(timer["only_when"])
          record["waiting"] = true
          return
        end

        if settle && scheduled?(timer) && record["fired_at"].blank?
          record["skip"] = record["skip"].to_i + 1
          next
        end

        record["fired_at"] = iso(@now)
        record.delete("override") if parse(record["override"]).present? && parse(record["override"]) <= @now
        next if settle

        @timer_fires << [timer["name"], due]
        @followups << timer["send"] if timer["send"].present?
      }
    end

    def scheduled?(timer)
      spec.value(timer.dig("at", "from"))&.dig("type") == "schedule"
    end

    def arming_of(timer)
      name = timer["while"]
      return [@object.created_at || @now, "always"] if name.blank?

      if spec.state?(name)
        record = @data.dig("states", spec.machine_of(name).to_s)
        return [nil, nil] unless record&.dig("state") == name

        [parse(record["since"]), record["entry"]]
      else
        record = @data.dig("checks", name)
        return [nil, nil] unless record&.dig("value") == true

        [parse(record["since"]), "check:#{record["since"]}"]
      end
    end

    def holds_now?(name)
      return true if name.blank?

      if spec.state?(name)
        @data.dig("states", spec.machine_of(name).to_s, "state") == name
      else
        @data.dig("checks", name, "value") == true
      end
    end

    def effective_values
      spec.values.to_h { |item|
        name = item["name"]
        [name, @data["values"].key?(name) ? @data["values"][name] : item["default"]]
      }
    end

    # One scheduled trigger per instance, at the next moment anything here
    # comes due. Moving it is a delete and a create; a stale one that still
    # fires only makes the instance look again, which changes nothing.
    def plan_wake
      moments = @held_moments.dup
      @data["timers"].each_value { |record|
        due = parse(record["due"])
        moments << due if due && !record["waiting"] && due > @now
      }
      at = moments.min
      current = @data["wake"]
      return if parse(current["at"]) == at && (at.nil? || current["id"].present?)

      ::ScheduledTrigger.where(id: current["id"]).not_started.destroy_all if current["id"].present?
      @data["wake"] = {}
      return if at.nil?

      schedule = ::ScheduledTrigger.create!(
        user_id:    @user.id,
        trigger:    WAKE_SCOPE.to_s,
        execute_at: at,
        name:       "#{@object.name} timers",
        data:       { object_id: @object.id },
      )
      ::Jil::Schedule.add_job(schedule) unless ::Jil::Schedule.far_future?(schedule)
      @data["wake"] = { "at" => iso(at), "id" => schedule.id }
    end

    # -- Triggers ------------------------------------------------------------

    def collect_transitions(before)
      spec.machines.each { |machine|
        name = machine["name"]
        old = before.dig("states", name)
        new = @data.dig("states", name)
        next if new.nil? || old&.dig("entry") == new["entry"]

        if old
          @transitions << {
            "machine" => name,
            "off"     => old["state"],
            "to"      => new["state"],
            "event"   => new["event"],
          }
        end
        @transitions << {
          "machine" => name,
          "on"      => new["state"],
          "from"    => old&.dig("state"),
          "event"   => new["event"],
        }
      }
      offs, ons = [], []
      spec.checks.each { |check|
        name = check["name"]
        old = before.dig("checks", name, "value")
        new = @data.dig("checks", name, "value")
        next if old.nil? || old == new

        (new ? ons : offs) << { "check" => name, (new ? "on" : "off") => name }
      }
      @transitions.concat(offs).concat(ons)
    end

    def emit_transitions
      base = base_payload
      @transitions.each { |transition| emit(base.merge(transition.compact)) }
    end

    def emit_timers
      base = base_payload
      @timer_fires.each { |name, due| emit(base.merge("timer" => name, "due" => iso(due))) }
    end

    def emit(payload)
      ::Jil.trigger(@user, TRIGGER_SCOPE, payload, auth: :trigger)
    end

    def base_payload
      snapshot(@data).merge("instance" => @object.name, "class" => @object.class_name)
    end

    # Every machine's state and every check's answer, so a listener can ask
    # about the rest of the instance: `on::roaming loose::true`.
    def snapshot(data)
      states = (data["states"] || {}).transform_values { |record| record["state"] }
      checks = (data["checks"] || {}).transform_values { |record| record["value"] == true }
      states.merge(checks)
    end

    def register_changed
      object_id = @object.id
      user = @user
      ::Jil::RefreshCoalescer.register([user.id, :state_machine_changed, object_id]) {
        fresh = ::JilObject.find_by(id: object_id)
        if fresh
          ::Jil.trigger(
            user, TRIGGER_SCOPE, self.class.new(fresh).changed_payload,
            auth: :trigger
          )
        end
      }
    end

    def refresh_watchers
      ::JilObject.where(user_id: @user.id).watching(@object.name.downcase).where.not(id: @object.id).find_each { |other|
        self.class.new(other).refresh!
      }
    end

    def route_ready?(route, data)
      current = data.dig("states", route["machine"], "state")
      ["*", current].include?(route["from"])
    end

    def iso(time)
      time&.utc&.iso8601(3)
    end

    def parse(value)
      return nil if value.blank?
      return value.in_time_zone if value.respond_to?(:in_time_zone) && !value.is_a?(::String)

      ::Time.zone.parse(value.to_s)
    rescue ::ArgumentError
      nil
    end
  end
end
