Mime::Type.register "image/png", :png
class QrLabelsController < ApplicationController
  before_action :authorize_admin
  skip_before_action :verify_authenticity_token
  before_action :set_qr

  def index
    render partial: "show" if request.xhr?
  end

  def show
    return render blank_response if @qr.blank?

    inline_response
  end

  private

  def inline_response
    send_data @qr, type: "image/png", disposition: "inline", stream: true
  end

  def set_qr
    if params[:box_id].present?
      box = current_user.inventory_boxes.from_key(params[:box_id])
      @url = box_url(box, host: "rdjn.me").gsub(/https?:\/\//, "").gsub(":3141", "")
      @title = box.name
    end

    if params[:game_id].present?
      game = GameTemplate.shared_with(current_user).find(params[:game_id])
      @url = game.short_url
      @title = game.name
    end

    @url ||= params[:url]
    @title ||= params[:title]

    return if @url.blank? || @title.blank?

    @qr = QrLabel.card(@url, title: @title)
  end

  def blank_response
    send_data "", type: "image/png", disposition: "inline", stream: true
  end
end
