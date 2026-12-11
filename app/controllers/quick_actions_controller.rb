class QuickActionsController < ApplicationController
  include QuickActionsHelper, AuthHelper

  layout "quick_actions"

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  helper_method :current_user, :user_signed_in?

  def get_create # *Sigh*... What am I even doing...?
    @page = current_user.user_dashboards.create!

    redirect_to dashboard_path(@page)
  end

  def show
    if params[:id].present?
      @page = current_user.user_dashboards.find(params[:id])
    else
      @page = current_user.user_dashboards.first_or_create!
    end
  end

  def update
    if params[:id].present?
      @page = current_user.user_dashboards.find(params[:id])
    else
      @page = current_user.user_dashboards.first_or_create!
    end
    @page.update(blocks: params.permit!.to_h[:blocks]) if params.key?(:blocks)

    head :ok
  end

  def sync_badge
    render json: { count: current_user.summonses.unanswered.reload.count }
  end

  def render_widget
    widget_hex = SecureRandom.hex(4)
    widget_data = params.permit!.to_h.except(:action, :controller)
    widget_html = render_to_string(
      partial: widget_data[:type],
      locals:  { widget_data: widget_data, hex: widget_hex },
    )
    modal_html = (
      case widget_data[:type].to_sym
      when :buttons
        render_to_string(
          partial: "widget_modal",
          locals:  { widget_data: widget_data, modal_id: "modal-#{widget_hex}" },
        )
        # Command modal currently expects modal to be present on load
        # when :speak
        #   render_to_string(
        #     partial: "widget_modal",
        #     locals: { widget_data: widget_data, modal_id: "modal-#{widget_hex}" }
        #   )
      end
    )

    render json: { html: widget_html, modal: modal_html }
  end
end
