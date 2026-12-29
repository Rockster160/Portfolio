# The guest list on an event, edited from its details on the calendar page.
# Every action answers with the event as the page reads it, guests included.
#
# Nothing here reaches anyone on the list. See AgendaGuest.
class AgendaGuestsController < ApplicationController
  include AgendaItemJson

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_item

  def create
    person = find_person
    return render json: { errors: ["Nobody to add."] }, status: :unprocessable_entity if person.blank?

    status = params[:status].presence || :invited
    return render_unknown_status unless AgendaGuest.statuses.key?(status.to_s)

    render json: agenda_item_json(@item.set_guests!([person], status: status))
  end

  def update
    guest = @item.guests.find_by(id: params[:id])
    return head :not_found if guest.nil?
    return render_unknown_status unless AgendaGuest.statuses.key?(params[:status].to_s)

    guest.update!(status: params[:status])
    render json: agenda_item_json(@item.reload)
  end

  def destroy
    @item.guests.find_by(id: params[:id])&.destroy!
    render json: agenda_item_json(@item.reload)
  end

  # Saves someone who's only a typed name as a contact of whoever is asking.
  def contact
    guest = @item.guests.find_by(id: params[:id])
    return head :not_found if guest.nil?

    guest.save_contact!(current_user)
    render json: agenda_item_json(@item.reload)
  end

  private

  # Phantom ids are accepted too: adding someone to an occurrence that has no
  # row yet writes the row first (AgendaItem#set_guests!).
  def set_item
    @item = AgendaItem.locate_for_user(params[:agenda_item_id], current_user, editable: true)
    head :not_found if @item.nil?
  end

  # One of their own contacts by id, or a typed name. A name is only taken for a contact when it's
  # all of that contact's name: "Sam" may well not be the Sam Jones they have saved.
  def find_person
    return current_user.contacts.find_by(id: params[:contact_id]) if params[:contact_id].present?

    name = params[:name].to_s.squish.first(100)
    current_user.contacts.named(name).first || name
  end

  def render_unknown_status
    render json: { errors: ["Unknown status."] }, status: :unprocessable_entity
  end
end
