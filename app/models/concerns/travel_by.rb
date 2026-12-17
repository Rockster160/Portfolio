# How a person gets to something with a place on it, and what that choice means
# for the trip: whether the car is started, how the time there is measured, and
# whether there is a trip at all.
#
# `call` is no trip, the same as `none`, and also says the thing IS a call: an
# interview over video, a meeting on the phone. That is what marks it as a
# meeting for anything hung off meetings (see AnchorFeeder).
module TravelBy
  extend ActiveSupport::Concern

  CHOICES = %i[car bike walk none call].freeze

  # The choices with no trip to make.
  NO_TRIP = %i[none call].freeze

  # The Distance Matrix mode each choice is measured in. A bike here is a
  # motorcycle, so it is timed on the road exactly like the car.
  DISTANCE_MODES = {
    car:  :driving,
    bike: :driving,
    walk: :walking,
  }.freeze

  # A name that makes an event with nowhere to go a call, the same as a join
  # link in its notes.
  CALL_NAME = /\b(?:interview|call|meeting|screening|stand-?up|1:1|zoom|teams)\b/i

  included do
    normalizes :travel_by, with: ->(value) { value.to_s.strip.downcase.presence || "car" }, apply_to_nil: true
    validates :travel_by, inclusion: { in: CHOICES.map(&:to_s) }
    before_validation :mark_as_call, on: :create
  end

  # The choice as the trip uses it. The `nonav` and `bike` note lines still
  # count: `nonav` means no travel whatever was picked, and `bike` turns the
  # default car into a ride while leaving an explicit walk alone.
  def travel_mode
    overrides = ::AgendaTravelChain::OverrideParser.parse(notes)
    return :none if overrides[:nonav] && travel_by.to_s != "call"

    chosen = travel_by.to_s.to_sym.presence_in(CHOICES) || :car
    return :bike if chosen == :car && overrides[:bike]

    chosen
  end

  def travels?
    NO_TRIP.exclude?(travel_mode)
  end

  def by_call?
    travel_by.to_s == "call"
  end

  # nil for `none` and `call`, which have nothing to measure.
  def distance_mode
    DISTANCE_MODES[travel_mode]
  end

  def starts_car?
    travel_mode == :car
  end

  # A timed event with nowhere physical to go that is plainly a call. Only the
  # default choices give way to it: a bike or a walk somebody picked is theirs.
  # `none` is what the form sends for any event without a place, so it doesn't
  # count as a choice.
  def call_shaped?
    return false unless travel_by.to_s.in?(%w[car none])
    return false unless event? && !all_day?
    return false unless ::AddressBook.non_travelable?(location)

    call_like?
  end

  private

  # However it arrived: typed in, said to the familiar, an invite, a sync.
  def mark_as_call
    self.travel_by = "call" if call_shaped?
  end

  # A link, a phone number or "online" as the place is a call by itself. With
  # no place at all it takes a join link in the notes, or the name.
  def call_like?
    return true if location.to_s.strip.present?

    ::AddressBook.meeting_link?(notes) || name.to_s.match?(CALL_NAME)
  end
end
