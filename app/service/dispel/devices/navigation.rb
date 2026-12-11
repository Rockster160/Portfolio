module Dispel
  module Devices
    # Where the car is navigating to. Before is the route it already had, from
    # the car data cache, or none.
    #
    # Putting back a previous route sends the car there again. Putting back
    # "none" can't be done: the car takes a destination but has no command to
    # drop one, so that dispel keeps the route and says so.
    module Navigation
      module_function

      TYPE = "navigation".freeze

      def around(input)
        return yield if ::Interaction.current.nil?

        before = destination
        result = yield
        Devices.record(
          TYPE, "car", before: { "destination" => before }, after: { "destination" => input.to_s },
          label: "route to #{input.to_s.squish.truncate(40)}"
        )
        result
      end

      def revert(effect)
        previous = effect.before["destination"].presence
        if previous.nil?
          return [:skipped, "Kept the #{effect.title}, the car can't be told to stop navigating"]
        end

        ::TeslaControl.me.navigate(previous)
        :applied
      end

      def destination
        trip = ::TeslaControl.me.cached_vehicle_data.to_h.with_indifferent_access[:trip]
        dest = trip.to_h[:destination] if trip
        dest.is_a?(Hash) ? (dest[:called].presence || dest[:street].presence) : dest.presence
      end
    end
  end
end
