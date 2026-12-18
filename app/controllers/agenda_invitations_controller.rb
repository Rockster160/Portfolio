# Asking people on a shared calendar to one of its events, from the event's
# details on the calendar page. Every action answers with the event as the page
# reads it. Unlike the guest list, everyone asked here is told (see
# AgendaInvitation).
class AgendaInvitationsController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_item

  # Body: { user_ids: [..] }, or { everyone: true } for everyone on the calendar.
  def create
    everyone = ActiveModel::Type::Boolean.new.cast(params[:everyone])
    users = invitable_users
    users = users.where(id: Array(params[:user_ids])) unless everyone
    if users.none?
      return render json: { errors: ["Pick someone on this calendar."] }, status: :unprocessable_entity
    end

    item = @item.invite!(users.to_a, by: current_user)
    render json: item.serialize(viewer: current_user)
  end

  # :id is the user who's no longer asked.
  def destroy
    @item.uninvite!(User.where(id: params[:id]))
    render json: @item.serialize(viewer: current_user)
  end

  private

  # Phantom ids are accepted too: asking someone to an occurrence that has no
  # row yet writes the row first (AgendaItem#invite!).
  def set_item
    @item = AgendaItem.locate_for_user(params[:agenda_item_id], current_user, editable: true)
    head :not_found if @item.nil?
  end

  def invitable_users
    @item.agenda.access_users.where.not(id: current_user.id)
  end
end
