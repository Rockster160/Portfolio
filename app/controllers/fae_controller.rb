class FaeController < ApplicationController
  BUTTON_MONITORS = [
    :"laundry-hers",
    :"food-hers",
    :"litter-hers",
    :"refill-litter-hers",
    :"laundry-mine",
    :"food-mine",
    :"litter-mine",
    :"refill-litter-mine",
  ].freeze

  before_action :authorize_user

  def show
    @list = current_user.ordered_lists.find_by(name: "Fae Chores")

    attunements = BUTTON_MONITORS.map { |monitor| "monitor::fae-btn-#{monitor}" }
    spells = current_user.accessible_spells.where(attunement: attunements).index_by(&:attunement)
    @spells = attunements.filter_map { |attunement| spells[attunement] }
  end
end
