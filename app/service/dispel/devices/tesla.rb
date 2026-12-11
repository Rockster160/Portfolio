module Dispel
  module Devices
    # The car. A read wakes it, so nothing here ever asks the car anything: the
    # state before a command is whatever the car data cache last held, read
    # only on the path that is about to send a command anyway.
    #
    # Only the commands whose result the cache reports are dispellable - climate,
    # locks, the set temperature. The trunk, the horn and the lights are
    # one-way. Seat and wheel heat, sentry and charging aren't in the cache, so
    # there is no "before" to go back to and they record nothing.
    module Tesla
      module_function

      TYPE = "tesla".freeze

      CLIMATE = { key: [:climate, :hvac_on], label: "car's climate" }.freeze
      LOCKS = { key: [:doors, :locked], label: "car's locks" }.freeze
      COMMANDS = {
        auto_conditioning_start: CLIMATE.merge(value: true),
        auto_conditioning_stop:  CLIMATE.merge(value: false),
        door_lock:               LOCKS.merge(value: true),
        door_unlock:             LOCKS.merge(value: false),
        set_temps:               { key: [:climate, :set_f], label: "car's temperature" },
      }.freeze

      ONE_WAY = {
        actuate_trunk: "the trunk opening",
        honk_horn:     "the honk",
        flash_lights:  "the flash of the lights",
      }.freeze

      # Wraps one command to the car. The command always goes out.
      def around(cmd, params, cached)
        return yield if ::Interaction.current.nil?

        spec = COMMANDS[cmd.to_sym]
        if spec.nil?
          label = ONE_WAY[cmd.to_sym]
          Devices.one_way(TYPE, label) if label
          return yield
        end

        before = cached.to_h.with_indifferent_access.dig(*spec[:key])
        result = yield
        after = spec.key?(:value) ? spec[:value] : fahrenheit(params)
        unless before.nil? || after.nil?
          Devices.record(
            TYPE, spec[:key].join("."), before: { "value" => before }, after: { "value" => after },
            label: spec[:label]
          )
        end
        result
      end

      # The cache can trail the car, so a reading that still shows the state
      # from before the command is taken as the command not having shown up
      # yet rather than someone having put it back.
      def revert(effect)
        key = effect.target_id.to_s.split(".").map(&:to_sym)
        current = ::TeslaControl.me.cached_vehicle_data.to_h.with_indifferent_access.dig(*key)
        wanted = effect.before["value"]
        unless current.nil? || close?(current, effect.after["value"]) || close?(current, wanted)
          return [:skipped, "Kept the #{effect.title}, changed since"]
        end

        write(key, wanted)
        :applied
      end

      def write(key, value)
        car = ::TeslaControl.me
        case key
        when [:climate, :hvac_on] then value ? car.start_car : car.off_car
        when [:doors, :locked] then car.doors(value ? :close : :open)
        when [:climate, :set_f] then car.set_temp(value)
        end
      end

      def fahrenheit(params)
        celsius = params.to_h.with_indifferent_access[:driver_temp]
        ((celsius.to_f * 9 / 5) + 32).round if celsius
      end

      def close?(a, b)
        a.is_a?(Numeric) && b.is_a?(Numeric) ? (a - b).abs <= 1 : a == b
      end
    end
  end
end
