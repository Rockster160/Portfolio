module Enchantments
  # Every change to an instance goes through here, in one shape:
  #
  #   1. lock the row and make the change (a shift's routes, a trait, a timer)
  #   2. work out every sign again from the new forms
  #   3. arm, re-arm, fire or cancel each timer to match
  #   4. keep ONE scheduled wake-up at the next moment anything is due
  #   5. save, then invoke the `enchantment` scope: offs, ons, timers
  #   6. once the whole chain is done, invoke `changed` from the final forms
  #
  # Everything is recomputed from the stored forms each time rather than
  # tracked change by change, so a missed update is put right by the next one.
  # The invocations run inline (Arcana.invoke is synchronous), so whatever the
  # attuned spells do has finished before the call that made the change
  # returns. `changed` rides Arcana::RefreshCoalescer's end-of-chain flush, which
  # is why it always reads the final forms.
  class Engine
    MAX_DEPTH = 15
    DEPTH_KEY = :enchantments_depth
    # How many slots one skip may pass over to reach one still ahead: a
    # schedule held for days still lands, and one that can't is left there.
    SKIP_LIMIT = 100

    attr_reader :object

    def self.create!(user, archetype, name, forms: {}, since: {}, traits: {}, definition: {})
      object = ::Instance.create!(
        user: user, archetype: archetype, name: name, definition: definition, data: {},
      )
      new(object).start!(forms: forms, since: since, traits: traits)
      object.reload.tap { |made| record_created(made) }
    end

    # An instance comes into being whole: the run that made it records one
    # `created` effect holding its first forms, so a dispel takes the row away
    # (and takes its wake-up with it) rather than emptying it.
    def self.record_created(object)
      ::Interaction.current&.record_effect!(
        kind:   :record,
        op:     :created,
        target: object,
        after:  ::Dispellable.normalize(object.attributes.slice(*::Instance.dispel_columns)),
        label:  object.name,
      )
    end

    def initialize(object)
      @object = object
      @user = object.user
    end

    def spec
      @spec ||= @object.spec
    end

    # Puts every enchantment in its first form, or the one given, as of
    # `since`. Settling marks timers already past as done instead of firing
    # them, so bringing an instance up never sets off a run of stale alerts.
    def start!(forms: {}, since: {}, traits: {})
      forms = forms.to_h.stringify_keys
      since = since.to_h.stringify_keys
      @first_save = true
      change(settle: true) {
        spec.enchantments.each { |enchantment|
          name = enchantment["name"]
          form_name = forms[name].presence&.to_s || spec.start_form(name)
          unless enchantment["forms"].any? { |item| item["name"] == form_name }
            raise Error, "`#{form_name}` is not one of #{name}'s forms"
          end

          set_form(name, form_name, at: parse(since[name]) || @now)
        }
        traits.each { |name, raw| write_trait(name.to_s, raw) }
        true
      }
    end

    # Sends a shift. True when anything moved; false when no route starts
    # from where the enchantments are, the shift is cooling down, or it is off.
    def shift!(shift_name)
      shift = spec.shift(shift_name)
      raise Error, "#{@object.archetype_name} has no shift `#{shift_name}`" if shift.nil?

      change {
        next false if shift["disabled"] || cooling?(shift)

        moved = apply_routes(shift)
        @data["cooldowns"][shift["name"]] = iso(@now) if moved && shift["cooldown"]
        moved
      }
    end

    # A change a hearth tablet already made by itself while the server couldn't
    # be reached (Familiar::HearthOffline), applied as of when it happened: the
    # date traits first, so a timer measured from one counts from that moment,
    # then the shift. Answers :moved, :unchanged, or :superseded when one of the
    # enchantments it would move has moved since `at` - the later change stands.
    def apply_at!(at, shift: nil, traits: {})
      shift = shift.presence && spec.shift(shift)
      change {
        at = [parse(at) || @now, @now].min
        routed = shift ? shift["routes"].pluck("enchantment").uniq : []
        superseded = routed.any? { |name|
          since = parse(@data.dig("forms", name, "since"))
          since.present? && since > at
        }
        next :superseded if superseded

        traits.to_h.each { |name, value| write_trait(name.to_s, value) }
        open = shift.present? && !shift["disabled"] && !cooling?(shift, at)
        moved = open && apply_routes(shift, at: at)
        @data["cooldowns"][shift["name"]] = iso(at) if moved && shift["cooldown"]
        moved || traits.present? ? :moved : :unchanged
      }
    end

    # Puts an enchantment in a form whatever the routes say - a correction.
    def force!(enchantment_name, form_name)
      enchantment = spec.enchantment(enchantment_name)
      if enchantment.nil?
        raise Error, "#{@object.archetype_name} has no enchantment `#{enchantment_name}`"
      end
      unless enchantment["forms"].any? { |item| item["name"] == form_name.to_s }
        raise Error, "`#{form_name}` is not one of #{enchantment_name}'s forms"
      end

      change {
        set_form(enchantment_name.to_s, form_name.to_s, shift: "force")
        true
      }
    end

    def set_trait!(name, raw)
      raise Error, "#{@object.archetype_name} has no trait `#{name}`" if spec.trait(name).nil?

      change {
        write_trait(name.to_s, raw)
        true
      }
    end

    def reset_trait!(name)
      raise Error, "#{@object.archetype_name} has no trait `#{name}`" if spec.trait(name).nil?

      change { !@data["traits"].delete(name.to_s).nil? }
    end

    def set_timer!(name, time)
      time = parse(time)
      return false if time.nil?

      timer_change(name) { |record|
        record.merge!("override" => iso(time)).except!("skipped", "waiting", "ready_at")
      }
    end

    def move_timer!(name, seconds)
      timer_change(name) { |record|
        due = parse(record["due"])
        next false if due.nil?

        record["override"] = iso(due + seconds.to_i)
        record.except!("waiting", "ready_at")
      }
    end

    # The next time this timer would come due is passed over and the ones
    # after it stay. A timer that isn't running, or has gone off and has
    # nothing more to do this time round, passes over its first time once it
    # runs again.
    #
    # A schedule timer that went off and is still running is the exception:
    # what it was for never happened, so that slot is the one being passed
    # over, and the timer takes up the first slot still ahead.
    def skip_timer!(name)
      timer = spec.timer(name)
      raise Error, "#{@object.archetype_name} has no timer `#{name}`" if timer.nil?

      change {
        name = name.to_s
        record = @data["timers"][name]
        spent = record.present? && record["fired_at"].present? && record["due"].blank?
        if record.nil? || (spent && !scheduled?(timer))
          @data["skip_next"][name] = @data["skip_next"][name].to_i + 1
        else
          record.delete("fired_at") if spent
          # Worked out in sync_timers, where the clock says what "next" is.
          record["skip_pending"] = true
        end
        true
      }
    end

    # Measures the timer from now, as if what it waits on had just begun. One
    # measured from another timer has no start of its own to measure from.
    def restart_timer!(name)
      anchor = spec.timer(spec.timer(name)&.dig("at", "from"))
      if anchor
        raise Error, "#{name} is measured from #{anchor["name"]}; restart #{anchor["name"]} instead"
      end

      timer_change(name) { |record|
        record.except!("fired_at", "override", "skip", "skipped", "waiting", "ready_at", "at")
        record["restarted_at"] = iso(@now)
      }
    end

    # Looks again with nothing changed: a timer or `held for` moment has come,
    # or an instance a sign reads has moved.
    def refresh!
      change { nil }
    end

    # Brings the instance in line with its archetype once the archetype has
    # changed: an enchantment it has no form in starts in its first form, and
    # the timers and the wake-up are worked out again. Nothing fires and
    # nothing is sent.
    def settle!
      change(settle: true) {
        spec.enchantments.each { |enchantment|
          name = enchantment["name"]
          current = @data.dig("forms", name, "form")
          next if enchantment["forms"].any? { |item| item["name"] == current }

          start = spec.start_form(name)
          start ? set_form(name, start) : @data["forms"].delete(name)
        }
        (@data["forms"].keys - spec.enchantments.pluck("name")).each { |name|
          @data["forms"].delete(name)
        }
        true
      }
    end

    # The instances whose signs read this one look again once it is gone.
    def destroy!
      readers = readers_scope.to_a
      ::Vow.where(id: @object.data.dig("wake", "id")).not_started.destroy_all
      @object.destroy!
      readers.each { |other| self.class.new(other).refresh! }
      @object
    end

    # -- Reading -----------------------------------------------------------

    def current_form(enchantment_name)
      @object.data.dig("forms", enchantment_name.to_s, "form")
    end

    def since(enchantment_name)
      parse(@object.data.dig("forms", enchantment_name.to_s, "since"))
    end

    # A form's or a sign's name, true while it holds.
    def holds?(name)
      name = name.to_s
      if spec.form?(name)
        current_form(spec.enchantment_of(name)) == name
      else
        @object.data.dig("signs", name, "holds") == true
      end
    end

    def trait(name)
      definition = spec.trait(name)
      return nil if definition.nil?

      traits = @object.data["traits"] || {}
      traits.key?(name.to_s) ? traits[name.to_s] : definition["default"]
    end

    # The trait as an Arcana line gets it: a duration in minutes, a date as a time.
    def arcana_trait(name)
      raw = trait(name)
      case spec.trait(name)&.dig("type")
      when "duration" then Duration.minutes(raw)
      when "date" then parse(raw)
      when "schedule" then Array.wrap(raw)
      else raw
      end
    end

    # When the timer next comes due; once a one-time timer has gone off, when
    # it did, for as long as it is still running. Nothing when it isn't. One
    # held back by "only when" gives the moment it will go off, when that is
    # only a matter of time.
    def timer_due(name)
      record = @object.data.dig("timers", name.to_s)
      return nil if record.nil? || record["skipped"]

      parse(record["ready_at"]) || parse(record["due"]) || parse(record["at"])
    end

    # Everything a page needs to draw the instance as it stands.
    def view
      data = @object.data
      {
        name:         @object.name,
        archetype:    @object.archetype_name,
        enchantments: spec.enchantments.map { |enchantment|
          record = data.dig("forms", enchantment["name"]) || {}
          {
            name:  enchantment["name"],
            form:  record["form"],
            since: record["since"],
            from:  record["from"],
            shift: record["shift"],
          }
        },
        signs:        spec.signs.map { |sign|
          record = data.dig("signs", sign["name"]) || {}
          { name: sign["name"], holds: record["holds"] == true, since: record["since"] }
        },
        timers:       spec.timers.map { |timer|
          record = data.dig("timers", timer["name"])
          {
            name:     timer["name"],
            armed:    record.present?,
            due:      record&.dig("ready_at") || record&.dig("due"),
            waiting:  record&.dig("waiting") == true,
            fired_at: record&.dig("fired_at"),
            skipped:  record&.dig("skipped") == true,
            disabled: timer["disabled"] == true,
          }
        },
        traits:       spec.traits.map { |item|
          stored = (data["traits"] || {}).key?(item["name"])
          {
            name:    item["name"],
            type:    item["type"],
            value:   trait(item["name"]),
            default: item["default"],
            changed: stored,
          }
        },
        shifts:       spec.shifts.map { |shift|
          disabled = shift["disabled"] == true
          ready = !disabled && shift["routes"].any? { |route| route_ready?(route, data) }
          { name: shift["name"], ready: ready, disabled: disabled }
        },
      }
    end

    def changed_payload
      snapshot(@object.data).merge(
        "instance"  => @object.name,
        "archetype" => @object.archetype_name,
        "changed"   => true,
      )
    end

    private

    def change(settle: false, &block)
      depth = ::Thread.current[DEPTH_KEY].to_i
      if depth >= MAX_DEPTH
        raise Error,
          "Enchantments kept setting each other off at #{@object.name}"
      end

      ::Thread.current[DEPTH_KEY] = depth + 1
      ::Time.use_zone(@user.timezone) {
        ::Arcana::RefreshCoalescer.coalesce { run_change(settle, &block) }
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
        recompute_signs(settle)
        sync_timers(settle)
        plan_wake
        collect_transitions(before)
        moved = before["forms"] != @data["forms"] || sign_answers(before) != sign_answers(@data)
        # A wake-up moving is bookkeeping: saved, but nothing an attunement can see.
        changed = before.except("wake") != @data.except("wake")
        if before != @data
          # The definition was checked when it was saved; an archetype edited
          # since must not stop the instance from moving.
          save_data
        end
      }

      unless settle
        emit_transitions
        emit_timers
        register_changed if changed
      end
      redraw_progress_widgets if changed
      refresh_readers if moved
      @followups.each { |shift| self.class.new(@object.reload).shift!(shift) }
      result
    end

    # The first forms are written with no update recorded, since
    # Engine.create! records the whole row as created.
    def save_data
      if @first_save
        @first_save = false
        # rubocop:disable Rails/SkipsModelValidations
        @object.update_columns(data: @data, updated_at: ::Time.current)
        # rubocop:enable Rails/SkipsModelValidations
      else
        @object.data = @data
        @object.save!(validate: false)
      end
    end

    def timer_change(name)
      raise Error, "#{@object.archetype_name} has no timer `#{name}`" if spec.timer(name).nil?

      change {
        record = @data["timers"][name.to_s]
        next false if record.nil?

        yield(record) != false
      }
    end

    def blank_data
      {
        "forms"     => {},
        "signs"     => {},
        "traits"    => {},
        "timers"    => {},
        "cooldowns" => {},
        "skip_next" => {},
        "wake"      => {},
      }
    end

    # -- Making the change ---------------------------------------------------

    def set_form(enchantment_name, to, shift: nil, at: @now)
      current = @data.dig("forms", enchantment_name)
      @data["forms"][enchantment_name] = {
        "form"  => to,
        "since" => iso(at),
        "entry" => ::SecureRandom.hex(4),
        "from"  => current&.dig("form"),
        "shift" => shift,
      }.compact
    end

    def apply_routes(shift, at: @now)
      moved = false
      routes_by = shift["routes"].group_by { |route| route["enchantment"] }
      routes_by.each { |enchantment_name, routes|
        current = @data.dig("forms", enchantment_name, "form")
        route = routes.find { |item| item["from"] == current } || routes.find { |item|
          item["from"] == "*"
        }
        next if route.nil?

        set_form(enchantment_name, route["to"], shift: shift["name"], at: at)
        moved = true
      }
      moved
    end

    def cooling?(shift, at=@now)
      last = parse(@data.dig("cooldowns", shift["name"]))
      shift["cooldown"].present? && last.present? && last + shift["cooldown"] > at
    end

    def write_trait(name, raw)
      type = spec.trait(name)&.dig("type")
      raise Error, "#{@object.archetype_name} has no trait `#{name}`" if type.nil?

      value = type == "duration" ? Duration.typed(raw) : Definition.cast_trait(type, raw)
      raise Error, "#{name} can't be a negative length" if type == "duration" && value&.negative?

      if type == "schedule"
        wrong = value.find { |time| !time.match?(Definition::TIME_RX) }
        raise Error, "`#{wrong}` isn't a time of day like 09:00" if wrong
      end

      @data["traits"][name] = value
    end

    # -- Signs ---------------------------------------------------------------

    def load_others
      names = spec.instances_read.map(&:downcase)
      return {} if names.empty?

      ::Instance.where(user_id: @user.id).where(
        "lower(name) IN (?)",
        names,
      ).includes(:archetype).index_by { |other|
        other.name.downcase
      }
    end

    def recompute_signs(settle)
      @held_moments = []
      spec.ordered_signs.each { |sign|
        holds = sign_holds?(sign)
        record = @data["signs"][sign["name"]]
        next if record && record["holds"] == holds

        since = settle && record.nil? && holds ? settled_since(sign) : @now
        @data["signs"][sign["name"]] = { "holds" => holds, "since" => iso(since) }
      }
      (@data["signs"].keys - spec.signs.pluck("name")).each { |name|
        @data["signs"].delete(name)
      }
    end

    def sign_holds?(sign)
      results = sign["parts"].map { |part| part_true?(part, sign["name"]) }
      sign["mode"] == "any" ? results.any? : results.all?
    end

    def part_true?(part, sign_name)
      holds, since = part_holds(part)
      holds &&= held?(since, part["held"], sign_name)
      part["not"] ? !holds : holds
    end

    def part_holds(part)
      if part["instance"].present?
        other = @others[part["instance"].downcase]
        return [false, nil] if other.nil?

        record = (
          if part["is"].present?
            other.data.dig("forms", other.spec.enchantment_of(part["is"]).to_s)
          else
            other.data.dig("signs", part["sign"])
          end
        )
        holds = (
          part["is"].present? ? record&.dig("form") == part["is"] : record&.dig("holds") == true
        )
        [holds, record&.dig("since")]
      elsif part["is"].present?
        record = @data.dig("forms", spec.enchantment_of(part["is"]).to_s)
        [record&.dig("form") == part["is"], record&.dig("since")]
      else
        record = @data.dig("signs", part["sign"])
        [record&.dig("holds") == true, record&.dig("since")]
      end
    end

    # A `held for` part is true once its moment has come; until then the
    # moment is remembered, so the wake-up lands on it.
    def held?(since, held, sign_name)
      return true if held.nil?

      started = parse(since)
      return false if started.nil?

      moment = started + held
      return true if moment <= @now + Clock::EARLY

      @held_moments << [moment, sign_name]
      false
    end

    # When a sign first comes up true on an instance being brought up, it has
    # been true since its parts were - not since this moment.
    def settled_since(sign)
      times = sign["parts"].filter_map { |part|
        holds, since = part_holds(part)
        next if part["not"] || !holds

        started = parse(since)
        started && part["held"] ? started + part["held"] : started
      }
      return @now if times.empty?

      sign["mode"] == "any" ? times.min : times.max
    end

    def sign_answers(data)
      (data["signs"] || {}).transform_values { |record| record["holds"] }
    end

    # -- Timers --------------------------------------------------------------

    def sync_timers(settle)
      traits = effective_traits
      clock = Clock.new(spec, @data, traits: traits, now: @now)
      spec.ordered_timers.each { |timer|
        name = timer["name"]
        armed_at, arming = arming_of(timer)
        if arming.nil? || timer["disabled"]
          @data["timers"].delete(name)
          next
        end

        record = @data["timers"][name]
        anchor_at = anchor_of(timer, clock, traits)
        quiet = false
        if record && record["arming"] == arming && record["anchor_at"] != anchor_at &&
            scheduled?(timer) && record["fired_at"].present?
          # Once it has gone off it isn't started over: a new schedule matters
          # from the slot after the one that went off, or next time round.
          record["anchor_at"] = anchor_at
        elsif record.nil? || record["arming"] != arming || record["anchor_at"] != anchor_at
          # A timer measured from another timer or a date starts over when
          # that moves: a ring for a skipped nap stops, and a potty timer
          # measured from the last trip through the door begins again with the
          # next one. One that already went off this time round doesn't go off
          # again for a new time that is already past.
          quiet = record.present? && record["arming"] == arming && record["fired_at"].present?
          kept = record["skip"] if record && record["arming"] == arming && scheduled?(timer)
          record = new_timer_record(timer, arming, anchor_at)
          record["skip"] = record["skip"].to_i + kept if kept
        end
        @data["timers"][name] = record
        advance(timer, record, clock, armed_at, settle: settle, quiet: quiet)
      }
      (@data["timers"].keys - spec.timers.pluck("name")).each { |name|
        @data["timers"].delete(name)
      }
    end

    # What the timer is measured from, as it stands. When it differs from what
    # the record was armed against, the record starts over.
    def anchor_of(timer, clock, traits)
      from = timer.dig("at", "from")
      if spec.timer(from)
        @data.dig("timers", from, "at")
      elsif spec.trait(from)&.dig("type") == "date"
        traits[from]
      elsif scheduled?(timer)
        clock.schedule_key(timer)
      end
    end

    # A schedule timer looks for slots from now on, so one armed long ago
    # (brought up with an old `since`, or added to the class later) never goes
    # off for a slot already behind it. Skips asked for before it ran are
    # spent here: a schedule passes over that many slots, anything else its
    # first time.
    def new_timer_record(timer, arming, anchor_at)
      name = timer["name"]
      scheduled = scheduled?(timer)
      record = {
        "arming"    => arming,
        "anchor_at" => anchor_at,
        "floor"     => (iso(@now) if scheduled),
      }.compact
      skips = @data["skip_next"].delete(name).to_i
      return record unless skips.positive?

      if scheduled
        record["skip"] = skips
      else
        record["skip_pending"] = true
        @data["skip_next"][name] = skips - 1 if skips > 1
      end
      record
    end

    # Fires the timer if it has come due, then leaves `due` on the next time.
    #
    # Settling (bringing an instance up) fires nothing and sends nothing: a
    # time already past counts as done. Waiting on "only when" is the one
    # exception - that is still to come, not already past. `quiet` does the
    # same for a timer that already went off and was started over.
    def advance(timer, record, clock, armed_at, settle:, quiet:)
      pass_over(timer, record, clock, armed_at) if record.delete("skip_pending")
      10.times {
        record.except!("waiting", "ready_at")
        due = clock.due(timer, record, armed_at)
        record["at"] = iso(due) if record["fired_at"].blank?
        record["due"] = iso(due)
        record.compact!
        return if due.nil? || !clock.arrived?(due)

        if quiet
          quiet = false
          went_off(timer, record, clock, due)
          record.delete("override")
          next
        end

        unless holds_now?(timer["only_when"])
          record["waiting"] = true
          ready = ready_at(timer["only_when"])
          record["ready_at"] = iso(ready) if ready
          return
        end

        went_off(timer, record, clock, due)
        record.delete("override") if parse(record["override"]).present? && parse(record["override"]) <= @now
        next if settle

        @timer_fires << [timer["name"], due]
        @followups << timer["send"] if timer["send"].present?
      }
    end

    # A timer that goes off at each slot remembers which slot this was, so the
    # next is the one after it; skips asked for up to here are spent.
    def went_off(timer, record, clock, due)
      record["fired_at"] = iso(@now)
      return unless timer["each_slot"]

      record["slot"] = iso(clock.slot_of(timer, due))
      record.delete("skip")
    end

    # Passes over the next time this timer comes due and keeps the ones after
    # it: the next slot of a schedule, the next repeat of one that repeats,
    # and the only time of one that goes off once.
    def pass_over(timer, record, clock, armed_at)
      due = clock.due(timer, record, armed_at)
      return if due.nil?

      every = clock.every(timer)
      slots_left = record["fired_at"].blank? || timer["each_slot"]
      if scheduled?(timer) && slots_left && record["override"].blank?
        skip_past_now(timer, record, clock, armed_at)
      elsif every
        record["override"] = iso([due, @now].max + every)
      else
        record["skipped"] = true
      end
    end

    # A held timer's next slot can already be behind the clock, and passing
    # over only that one leaves it waiting on another slot that has also gone
    # by. So the skip goes on to the first slot still ahead.
    def skip_past_now(timer, record, clock, armed_at)
      SKIP_LIMIT.times do
        record["skip"] = record["skip"].to_i + 1
        due = clock.due(timer, record, armed_at)
        break if due.nil? || due > @now
      end
    end

    def scheduled?(timer)
      spec.trait(timer.dig("at", "from"))&.dig("type") == "schedule"
    end

    def arming_of(timer)
      name = timer["while"]
      return [@object.created_at || @now, "always"] if name.blank?

      if spec.form?(name)
        record = @data.dig("forms", spec.enchantment_of(name).to_s)
        return [nil, nil] unless record&.dig("form") == name

        [parse(record["since"]), record["entry"]]
      else
        record = @data.dig("signs", name)
        return [nil, nil] unless record&.dig("holds") == true

        [parse(record["since"]), "sign:#{record["since"]}"]
      end
    end

    # When a sign that doesn't hold yet will, if nothing else changes: each
    # part false only because it hasn't been held long enough comes true once
    # it has. Nothing when it waits on something that has to happen first.
    def ready_at(name)
      sign = spec.sign(name)
      return nil if sign.nil?

      moments = sign["parts"].map { |part| part_ready_at(part, sign["name"]) }
      return moments.compact.min if sign["mode"] == "any"

      moments.all? ? moments.max : nil
    end

    def part_ready_at(part, sign_name)
      return @now if part_true?(part, sign_name)
      return nil if part["not"] || part["held"].nil?

      holds, since = part_holds(part)
      started = parse(since)
      holds && started ? started + part["held"] : nil
    end

    def holds_now?(name)
      return true if name.blank?

      if spec.form?(name)
        @data.dig("forms", spec.enchantment_of(name).to_s, "form") == name
      else
        @data.dig("signs", name, "holds") == true
      end
    end

    def effective_traits
      spec.traits.to_h { |item|
        name = item["name"]
        [name, @data["traits"].key?(name) ? @data["traits"][name] : item["default"]]
      }
    end

    # One vow per instance, at the next moment anything here
    # comes due. Moving it is a delete and a create; a stale one that still
    # fires only makes the instance look again, which changes nothing.
    def plan_wake
      timers = []
      @data["timers"].each { |name, record|
        due = parse(record["waiting"] ? record["ready_at"] : record["due"])
        timers << [due, name] if due && due > @now
      }
      at = (timers + @held_moments).map(&:first).min
      current = @data["wake"]
      return if parse(current["at"]) == at && (at.nil? || wake_waiting?(current["id"]))

      ::Vow.where(id: current["id"]).not_started.destroy_all if current["id"].present?
      @data["wake"] = {}
      return if at.nil?

      waking = wake_reasons(timers, at)
      schedule = ::Vow.create!(
        user_id:    @user.id,
        invoke:     WAKE_SCOPE.to_s,
        execute_at: at,
        name:       "#{@object.name}: #{waking.map(&:titleize).join(", ")}",
        data:       { object_id: @object.id, instance: @object.name, waking: waking },
      )
      ::Arcana::Vows.add_job(schedule) unless ::Arcana::Vows.far_future?(schedule)
      @data["wake"] = { "at" => iso(at), "id" => schedule.id }
    end

    # The timers due at the wake-up, or when none are, the signs that come
    # true then, so the vow says what it is for.
    def wake_reasons(timers, at)
      names = timers.select { |due, _| due == at }.map(&:last)
      names = @held_moments.select { |due, _| due == at }.map(&:last) if names.empty?
      names.uniq
    end

    # The row the instance remembers can be gone (a dispel took it away) or
    # already running, and then it wakes nothing.
    def wake_waiting?(id)
      id.present? && ::Vow.not_started.exists?(id: id)
    end

    # -- Invocations ---------------------------------------------------------

    def collect_transitions(before)
      spec.enchantments.each { |enchantment|
        name = enchantment["name"]
        old = before.dig("forms", name)
        new = @data.dig("forms", name)
        next if new.nil? || old&.dig("entry") == new["entry"]

        if old
          @transitions << {
            "enchantment" => name,
            "off"         => old["form"],
            "to"          => new["form"],
            "shift"       => new["shift"],
          }
        end
        @transitions << {
          "enchantment" => name,
          "on"          => new["form"],
          "from"        => old&.dig("form"),
          "shift"       => new["shift"],
        }
      }
      offs, ons = [], []
      spec.signs.each { |sign|
        name = sign["name"]
        old = before.dig("signs", name, "holds")
        new = @data.dig("signs", name, "holds")
        next if old.nil? || old == new

        (new ? ons : offs) << { "sign" => name, (new ? "on" : "off") => name }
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
      ::Arcana.invoke(@user, INVOKE_SCOPE, payload, auth: :invoke)
    end

    def base_payload
      snapshot(@data).merge("instance" => @object.name, "archetype" => @object.archetype_name)
    end

    # Every enchantment's form and every sign's answer, so an attunement can
    # ask about the rest of the instance: `on::roaming loose::true`.
    def snapshot(data)
      forms = (data["forms"] || {}).transform_values { |record| record["form"] }
      signs = (data["signs"] || {}).transform_values { |record| record["holds"] == true }
      forms.merge(signs)
    end

    # The flush runs once the change has unwound, so the depth it was raised
    # at goes with it: a `changed` attunement that changes the same instance
    # again is one level deeper each time round, and stops at MAX_DEPTH.
    def register_changed
      object_id = @object.id
      user = @user
      depth = ::Thread.current[DEPTH_KEY].to_i
      ::Arcana::RefreshCoalescer.register([user.id, :enchantment_changed, object_id]) {
        fresh = ::Instance.find_by(id: object_id)
        next if fresh.nil?

        outer = ::Thread.current[DEPTH_KEY]
        ::Thread.current[DEPTH_KEY] = depth
        begin
          ::Arcana.invoke(
            user, INVOKE_SCOPE, self.class.new(fresh).changed_payload,
            auth: :invoke
          )
          ::Familiar::HearthOffline.changed(fresh)
        ensure
          ::Thread.current[DEPTH_KEY] = outer
        end
      }
    end

    # The phone's Progress widget counts down timers switched to show their progress, so
    # one arming, moving or ending has it ask again.
    def redraw_progress_widgets
      return unless spec.timers.any? { |timer| timer["progress"] }

      ::AppPush.reload_widgets_later([@user])
    end

    def refresh_readers
      readers_scope.find_each { |other| self.class.new(other).refresh! }
    end

    def readers_scope
      scope = ::Instance.where(user_id: @user.id).reading(@object.name.downcase)
      scope.where.not(id: @object.id)
    end

    def route_ready?(route, data)
      current = data.dig("forms", route["enchantment"], "form")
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
