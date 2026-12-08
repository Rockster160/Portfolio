# How a person gets to something with a place on it, and what that choice means
# for the trip: whether the car is started, how the time there is measured, and
# whether there is a trip at all.
module TravelBy
  extend ActiveSupport::Concern

  CHOICES = %i[car bike walk none].freeze

  # The Distance Matrix mode each choice is measured in. A bike here is a
  # motorcycle, so it is timed on the road exactly like the car.
  DISTANCE_MODES = {
    car:  :driving,
    bike: :driving,
    walk: :walking,
  }.freeze

  included do
    normalizes :travel_by, with: ->(value) { value.to_s.strip.downcase.presence || "car" }, apply_to_nil: true
    validates :travel_by, inclusion: { in: CHOICES.map(&:to_s) }
  end

  # The choice as the trip uses it. The `nonav` and `bike` note lines still
  # count: `nonav` means no travel whatever was picked, and `bike` turns the
  # default car into a ride while leaving an explicit walk alone.
  def travel_mode
    overrides = ::AgendaTravelChain::OverrideParser.parse(notes)
    return :none if overrides[:nonav]

    chosen = travel_by.to_s.to_sym.presence_in(CHOICES) || :car
    return :bike if chosen == :car && overrides[:bike]

    chosen
  end

  # nil for `none`, which has nothing to measure.
  def distance_mode
    DISTANCE_MODES[travel_mode]
  end

  def starts_car?
    travel_mode == :car
  end
end
