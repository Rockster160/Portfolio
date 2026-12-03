# The readings page, and the endpoint anything outside the app posts a value
# to. One value per request: what to send and under which key is the caller's
# business, and the key's rule decides whether it becomes a new row.
class ReadingsController < ApplicationController
  before_action :authorize_user, except: :create
  # An API key carries no session, so there is no token to check. A browser
  # post without one still needs the token.
  skip_before_action :verify_authenticity_token, if: :api_post?

  def index
    @keys = ::ReadingKey.where(user: current_user).ordered.includes(:open_reading, :writer).to_a
    @rules = ::ReadingRule.where(user: current_user).ordered.to_a
    @counts = ::Reading.where(reading_key: @keys).group(:reading_key_id).count
  end

  # POST /readings  { key:, value:, at: }
  def create
    return head(:unauthorized) if current_user.nil? || current_user.guest?

    at = (::Time.zone.parse(params[:at].to_s) if params[:at].present?)
    writer = (::ApiKey.find_by(id: @auth_type_id) if @auth_type == :api_key)
    result = ::Readings::Record.call(
      current_user,
      params[:key],
      value_param,
      at:     at,
      writer: writer,
    )
    return render(json: { recorded: false }) if result.nil?

    render json: result.reading.to_h.merge(extended: result.extended), status: :created
  rescue ::Readings::Invalid, ::ArgumentError => e
    render json: { message: e.message }, status: :unprocessable_entity
  end

  private

  def api_post?
    action_name == "create" && request.authorization.present?
  end

  # JSON keeps a number a number and a point an array; a form post sends
  # strings, which the recorder reads as what they spell.
  def value_param
    raw = params[:value]
    raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
  end
end
