class Jil::PagesController < ApplicationController
  before_action :authorize_user

  # JSON is the `[jil:ID]` embed: the same run, rendered with embeds off so a
  # task returning its own marker stops there.
  def show
    @task = current_user.tasks.find(params[:id])
    params_in = params.except(:controller, :action, :id, :format).permit!.to_h
    input_data = { page: true, params: params_in }

    executor = Jil::Executor.call(
      current_user, @task.code, input_data,
      task: @task, auth: jil_auth_type, auth_id: jil_auth_id, trigger_scope: :page
    )
    result = executor.ctx[:return_val]
    result = result.is_a?(Hash) ? result.with_indifferent_access : { content: result }

    @title = result[:title].presence || @task.name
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
