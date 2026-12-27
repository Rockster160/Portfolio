# The signed-in person's own reminders for an event, or for every date of the
# series it's in. Anyone who can see an event can set theirs. Answers with the
# event and their preferences, which is where the page keeps their reminders.
class AgendaRemindersController < ApplicationController
  include AgendaItemJson

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  # Body: { minutes: [30, 1440] }, { minutes: [] } for none, or { minutes: "default" } to go back
  # to their default. `series: true` is every date of a repeating event.
  def update
    item = AgendaItem.locate_for_user(params[:agenda_item_id], current_user)
    return head :not_found if item.nil?

    series = ActiveModel::Type::Boolean.new.cast(params[:series]) && !item.guest_viewer?(current_user)
    AgendaReminder.set!(current_user, item, minutes: minutes, series: series)
    # Setting it on one date can have written that date's row.
    item = AgendaItem.locate_for_user(params[:agenda_item_id], current_user) || item
    render json: agenda_item_json(item).merge(
      preferences: AgendaPreference.for(current_user).serialize_for_client,
    )
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  private

  def minutes
    return :default if params[:minutes].to_s == "default"

    AgendaReminder.list(params[:minutes])
  end
end
