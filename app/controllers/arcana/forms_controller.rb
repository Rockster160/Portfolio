# A spell drawn as a page of its own: opened, it returns the questions to ask,
# and submitted, it gets the answers. A form can be shared like any spell, and
# then runs as its owner for whoever opens it - so it reads and files into the
# owner's records, and its searches look through them too.
class Arcana::FormsController < ApplicationController
  before_action :authorize_user
  before_action :set_spell

  def show
    input_data = { form: true, params: extra_params }

    executor = ::Arcana.cast(
      @spell.user, @spell.code, input_data,
      spell: @spell, auth: arcana_auth_type, auth_id: arcana_auth_id, invoked_scope: :form
    )
    result = (executor.ctx[:return_val] || {})
    result = result.with_indifferent_access if result.is_a?(Hash)

    if result[:redirect].present?
      return redirect_to result[:redirect], notice: result[:notice]
    end

    @title = result[:title].presence || @spell.name
    @content = result[:content]
    @options = Array.wrap(result[:options]).flatten.select { |q| q.is_a?(Hash) }
    @extra_params = extra_params
  end

  def submit
    original = JSON.parse(params[:original_params] || "{}") rescue {}
    input_data = {
      form:     true,
      response: params[:response]&.permit!.to_h,
      params:   original,
    }

    executor = ::Arcana.cast(
      @spell.user, @spell.code, input_data,
      spell: @spell, auth: arcana_auth_type, auth_id: arcana_auth_id, invoked_scope: :form
    )
    result = (executor.ctx[:return_val] || {})
    result = result.with_indifferent_access if result.is_a?(Hash)

    if result[:redirect].present?
      redirect_to result[:redirect], notice: result[:notice]
    else
      # Re-render as page with the result content
      @title = result[:title].presence || @spell.name
      @content = result[:content]
      @options = Array.wrap(result[:options]).flatten.select { |q| q.is_a?(Hash) }
      @extra_params = extra_params
      render :show
    end
  end

  private

  def set_spell
    @spell = current_user.accessible_spells.find(params[:id])
  end

  def extra_params
    params.except(:controller, :action, :id, :response).permit!.to_h
  end
end
