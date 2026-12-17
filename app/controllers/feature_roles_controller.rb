# The site admin's editor for feature roles: what each grants, who it is given
# to, and who holds it. Every change saves as it is made and answers JSON.
class FeatureRolesController < ApplicationController
  before_action :require_me
  before_action :set_role, except: [:index, :create]

  def index
    @roles = ::FeatureRole.order(:given_to, :name)
    @holders = holders_by_role(@roles)
    @usernames = ::User.where.not(role: :guest).where.not(username: [nil, ""]).order(:username)
    @usernames = @usernames.pluck(:username)
  end

  def create
    role = ::FeatureRole.new(name: params.dig(:feature_role, :name))
    return refuse(role) unless role.save

    render json: {
      html: render_to_string(partial: "feature_roles/role", formats: [:html], locals: {
        role:    role,
        holders: [],
        open:    true,
      }),
    }
  end

  def update
    attrs = params.fetch(:feature_role, {}).permit(:name, :given_to, :flag, :held)
    @role.name = attrs[:name] if attrs.key?(:name)
    @role.given_to = attrs[:given_to] if attrs[:given_to].in?(::FeatureRole.given_tos.keys)
    @role.set_flag(attrs[:flag], attrs[:held].to_s == "true") if attrs.key?(:flag)
    return refuse(@role) unless @role.save

    render json: role_json
  end

  def destroy
    @role.destroy!
    render json: { deleted: @role.id }
  end

  def add_holder
    user = ::User.by_username(params[:username].to_s.strip).where.not(role: :guest).first
    return render json: { message: "No one is called #{params[:username]}" }, status: :not_found unless user

    ::UserFeatureRole.find_or_create_by!(user: user, feature_role: @role)
    render json: { id: user.id, username: user.username, path: remove_holder_path(user) }
  end

  def remove_holder
    ::UserFeatureRole.find_by(feature_role: @role, user_id: params[:user_id])&.destroy!
    render json: { removed: params[:user_id].to_i }
  end

  private

  def require_me
    head :not_found unless current_user&.me?
  end

  def set_role
    @role = ::FeatureRole.find(params[:id])
  end

  def refuse(role)
    render json: { message: role.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  def role_json
    { id: @role.id, name: @role.name, given_to: @role.given_to, flags: @role.flags }
  end

  def remove_holder_path(user)
    holder_system_feature_role_path(@role, user_id: user.id)
  end

  def holders_by_role(roles)
    pairs = ::UserFeatureRole.where(feature_role: roles).joins(:user).order("users.username")
    pairs = pairs.pluck(:feature_role_id, :"users.id", :"users.username")
    pairs.group_by(&:first).transform_values { |rows| rows.map { |_, id, name| [id, name] } }
  end
end
