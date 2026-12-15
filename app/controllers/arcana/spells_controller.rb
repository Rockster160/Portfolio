class Arcana::SpellsController < ApplicationController
  before_action :authorize_user
  skip_before_action :verify_authenticity_token # User is authorized and we don't want to prevent JS

  def index
    if params[:archived].present?
      @archived = true
      @root_spells = current_user.spells.archived.order(archived_at: :desc)
      @tomes = Tome.none
      @shared_spells = current_user.accessible_spells.none
    else
      @tomes = current_user.tomes.includes(:children, spells: []).roots.ordered
      @root_spells = current_user.spells.active.where(tome_id: nil).order(sort_order: :desc)
      @shared_spells = current_user.accessible_spells.active.where.not(user_id: current_user.id)
    end
  end

  def reorder
    if params[:item_id].present? && params[:item_type].present?
      tome_id = params[:tome_id].presence
      if params[:item_type] == "tome"
        tome = current_user.tomes.find(params[:item_id])
        if tome_id.present? && (tome.id.to_s == tome_id.to_s || tome.ancestor_of?(current_user.tomes.find(tome_id)))
          render json: { error: "Cannot nest tome inside itself" }, status: :unprocessable_entity
          return
        end
        tome.update_column(:parent_id, tome_id)
      else
        spell = current_user.spells.find(params[:item_id])
        spell.update_column(:tome_id, tome_id)
      end
    end

    if params[:child_ids].present?
      count = params[:child_ids].size
      params[:child_ids].each_with_index do |child_key, idx|
        type, id = child_key.split(":")
        sort_value = count - idx
        if type == "tome"
          current_user.tomes.where(id: id).update_all(sort_order: sort_value)
        else
          current_user.spells.where(id: id).update_all(sort_order: sort_value)
        end
      end
    end

    Spell.recompute_tree_order(current_user)
    head :ok
  end

  def show
    @spell = current_user.accessible_spells.find(params[:id])
    @readonly = @spell.user_id != current_user.id

    render "form", layout: "arcana"
  end

  def invoke
    @spell = current_user.accessible_spells.from_key(params[:id])
  end

  def new
    @spell = current_user.spells.new(attunement: params[:attunement].presence)

    render "form", layout: "arcana"
  end

  def create
    @spell = current_user.spells.create(spell_params)
    return render_spell_errors unless @spell.persisted?

    render json: {
      data:     @spell.serialize,
      url:      arcana_spell_path(@spell),
      warnings: @spell.prophecy_warnings,
    }
  end

  def update
    @spell = current_user.spells.find(params[:id])
    return render_spell_errors unless @spell.update(spell_params)

    render json: {
      data:     @spell.serialize,
      url:      arcana_spell_path(@spell),
      warnings: @spell.prophecy_warnings,
    }
  end

  def duplicate
    original_spell = current_user.spells.find(params[:id])
    @spell = original_spell.dup
    @spell.update!(
      name:         "#{@spell.name} (Copy)",
      last_status:  nil,
      last_cast_at: nil,
      sort_order:   nil,
      uuid:         nil,
      tome_id:      original_spell.tome_id,
    )

    redirect_to arcana_spell_path(@spell)
  end

  def cast
    @spell = current_user.accessible_spells.find_by(id: params[:id]) unless params[:id] == "new"
    is_owner = @spell.nil? || @spell.user_id == current_user.id
    code = is_owner ? (params[:code].presence || @spell&.code) : @spell.code
    run_as_user = is_owner ? current_user : @spell.user
    data = params[:data].presence&.permit!&.to_unsafe_h

    ::Arcana::Casting.async_call(run_as_user, code, data || {}, spell: @spell, auth: :cast, auth_id: current_user.id)

    head :ok
  end

  def archive
    @spell = current_user.spells.find(params[:id])
    @spell.archive!
    redirect_to arcana_spells_path
  end

  def unarchive
    @spell = current_user.spells.find(params[:id])
    @spell.unarchive!
    redirect_to arcana_spell_path(@spell)
  end

  def shared_users
    @spell = current_user.spells.find(params[:id])
    username = params[:username].to_s.strip

    if params[:remove].present?
      user = User.find_by(id: params[:remove])
      @spell.shared_spells.where(user: user).destroy_all if user
    elsif username.present?
      user = User.by_username(username).first
      if user && user.id != current_user.id
        @spell.shared_spells.find_or_create_by(user: user)
      end
    end

    render json: { shared_users: @spell.shared_users.map { |u| { id: u.id, username: u.username } } }
  end

  private

  # The editor's save button reads `errors` off a non-2xx body. Without this a
  # rejected save rendered 200 with the pre-save record, so a bad prophecy looked
  # like it had been accepted.
  def render_spell_errors
    render json: { errors: @spell.errors.full_messages }, status: :unprocessable_entity
  end

  def spell_params
    params.require(:spell).permit(
      :name,
      :prophecy,
      :attunement,
      :code,
      :enabled,
      :description,
      :familiar_enabled,
      :cast_note,
    )
  end
end
