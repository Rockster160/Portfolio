# Asking people to an event, from its details, the forms or quick add. Every
# action answers with the event as the page reads it. Unlike the guest list,
# everyone asked here is told (see AgendaInvitation).
class AgendaInvitationsController < ApplicationController
  include AgendaItemJson

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest
  before_action :set_item

  # Body: { user_ids: [..] } for people they know, { address: ".." } for the exact username or
  # email of anyone with an account, or { everyone: true } for everyone on the calendar.
  def create
    users = asked
    return refuse("Nobody here goes by #{params[:address]}") if users.empty? && params[:address].present?
    return refuse("Pick someone to invite") if users.empty?

    render json: agenda_item_json(@item.invite!(users, by: current_user))
  end

  # :id is the user who's no longer asked.
  def destroy
    @item.uninvite!(User.where(id: params[:id]))
    render json: agenda_item_json(@item)
  end

  private

  # Phantom ids are accepted too: asking someone to an occurrence that has no
  # row yet writes the row first (AgendaItem#invite!).
  def set_item
    @item = AgendaItem.locate_for_user(params[:agenda_item_id], current_user, editable: true)
    head :not_found if @item.nil?
  end

  def asked
    if ActiveModel::Type::Boolean.new.cast(params[:everyone])
      return @item.agenda.access_users.where.not(id: current_user.id).to_a
    end

    people = current_user.known_people.where(id: Array(params[:user_ids])).to_a
    people |= [addressed].compact if params[:address].present?
    people
  end

  # Exact, so nobody can go looking through who has an account.
  def addressed
    text = params[:address].to_s.strip
    found = text.include?("@") ? User.by_email(text.downcase).first : User.by_username(text).first
    found unless found&.id == current_user.id
  end

  def refuse(message)
    render json: { errors: [message] }, status: :unprocessable_entity
  end
end
