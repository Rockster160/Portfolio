# A box's Sharing window. Both answers are what it shows, drawn from what was saved.
class BoxSharingsController < ApplicationController
  include AnswersForBoxes

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  def show
    render_section
  end

  def update
    if params.key?(:match)
      ActiveModel::Type::Boolean.new.cast(params[:match]) ? sharing.match! : sharing.customize!
    else
      sharing.set!(params[:permission], user_id: params[:user_id].presence)
    end

    render_section
  end

  private

  def render_section
    render partial: "inventory_management/sharing", formats: :html, locals: { sharing: sharing }
  end

  def sharing
    @sharing ||= BoxSharing.new(current_user.boxes.find(params[:box_id]))
  end
end
