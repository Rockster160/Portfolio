class Arcana::ScrollsController < ApplicationController
  before_action :authorize_user

  # JSON is the `[arcana:ID]` embed: the same run, rendered with embeds off so a
  # spell returning its own marker stops there.
  def show
    @spell = current_user.spells.find(params[:id])
    params_in = params.except(:controller, :action, :id, :format).permit!.to_h
    input_data = { page: true, params: params_in }

    executor = ::Arcana.cast(
      current_user, @spell.code, input_data,
      spell: @spell, auth: arcana_auth_type, auth_id: arcana_auth_id, invoked_scope: :page
    )
    result = executor.ctx[:return_val]
    result = result.is_a?(Hash) ? result.with_indifferent_access : { content: result }

    @title = result[:title].presence || @spell.name
    @content = result[:content].to_s

    respond_to do |format|
      format.html
      format.json {
        html = Markdown.new(@content, user: current_user, embeds: false).to_html
        render json: { title: @title, html: html }
      }
    end
  end
end
