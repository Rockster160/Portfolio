module AgendaTravelChain
  # The drive for each person asked to an event whose calendar they aren't on: from their own
  # home and back, since the event's own travel is the calendar owner's. Runs after the owner's
  # chain for the day, which decides whether the event is somewhere to travel to and resolves
  # the address. The owner's `from:` and `to:` notes and their other events that day don't apply.
  #
  # Kept per person under `metadata["guest_travel"][user_id]`, in the shape of
  # `metadata["travel"]`, and left out of every payload but their own (AgendaItem#travel_hash).
  class Guests
    KEY = "guest_travel".freeze

    def initialize(owner, date)
      @owner = owner
      @date = date
    end

    def run
      changed = items.select { |item| store(item, travel_for_guests(item)) }
      changed.each(&:broadcast!)
    end

    private

    def items
      zone = ActiveSupport::TimeZone[@owner.timezone] || Time.zone
      day = zone.local(@date.year, @date.month, @date.day)
      scope = AgendaItem.not_cancelled.event.where(all_day: false, start_at: day..(day + 1.day))
      scope = scope.where(agenda_id: Agenda.where(user_id: @owner.id).select(:id))
      asked = scope.where(id: AgendaInvitation.select(:agenda_item_id))
      # One nobody is asked to any more still has to let go of their drives.
      asked.or(scope.where("agenda_items.metadata ? :key", key: KEY)).includes(:agenda)
    end

    def travel_for_guests(item)
      address = item.metadata.dig("travel", "location_address")
      return {} if address.blank?

      User.where(id: item.guest_viewer_ids).filter_map { |guest|
        travel = travel_for(guest, item, address)
        [guest.id.to_s, travel] if travel
      }.to_h
    end

    def travel_for(guest, item, address)
      resolver = Resolver.new(guest)
      home = resolver.home&.street
      return if home.blank?

      mode = ::TravelBy::DISTANCE_MODES.fetch(item.travel_mode, :driving)
      there = resolver.travel_seconds(home, address, at: item.start_at, mode: mode)
      return if there.nil?

      back = resolver.travel_seconds(address, home, at: item.end_at, mode: mode) if item.end_at
      {
        "location_address"    => address,
        "travel_from_kind"    => Service::FROM_KIND_HOME,
        "travel_seconds"      => there,
        "travel_minutes"      => (there / 60.0).ceil,
        "leave_at"            => item.start_at.to_i - (item.arrive_early_minutes.to_i * 60) - there,
        "post_travel_to_kind" => (Service::FROM_KIND_HOME if back),
        "post_travel_seconds" => back,
        "post_travel_minutes" => (back && (back / 60.0).ceil),
        "post_arrive_at"      => (back && (item.end_at.to_i + back)),
      }.compact
    end

    # Whether anything changed. `update_columns`, as in Service, so it doesn't set off
    # another run.
    def store(item, travel)
      item.with_lock {
        next false if item.metadata.fetch(KEY, {}) == travel

        metadata = item.metadata.except(KEY)
        metadata = metadata.merge(KEY => travel) if travel.any?
        item.update_columns(metadata: metadata, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
        true
      }
    end
  end
end
