class RecipesController < ApplicationController
  # The print slot holding the QR code to the recipes page beside reminder rows
  # typed on the card itself.
  KITCHEN_CARD = :kitchen_card

  before_action :authorize_user_or_guest, :set_recipe
  skip_before_action :authorize_user_or_guest, only: [:print]
  before_action :authorize_user, only: [:print]
  before_action :authorize_owner, only: [:edit, :update, :destroy]

  def index
    @recipes = Recipe.viewable(current_user).order(:created_at)
  end

  def show
  end

  def new
    @recipe = current_user.recipes.new

    render :form
  end

  def edit
    render :form
  end

  def create
    @recipe = current_user.recipes.new(recipe_params)

    if @recipe.save
      redirect_to @recipe
    else
      render :form
    end
  end

  def update
    if @recipe.update(recipe_params)
      redirect_to @recipe
    else
      render :form
    end
  end

  def destroy
    if @recipe.destroy
      redirect_to recipes_path
    else
      redirect_to @recipe,
        alert: "Failed to delete recipe: #{@recipe.errors.full_messages.join("\n")}"
    end
  end

  def print
    @layout = %i[card full].map(&:to_s).include?(params[:layout]) ? params[:layout].to_sym : :card
    slot_count = @layout == :card ? 4 : 1

    raw_slots = params[:slots].to_s.split(",", slot_count).map { |s| s.strip.presence }
    raw_slots = raw_slots + Array.new(slot_count - raw_slots.length, nil)

    parsed = raw_slots.map { |token| token.to_s.match(/\A(?:(p)?(\d+)|(k))\z/) }
    recipe_ids = parsed.filter_map { |m| m[2].to_i if m && m[2] && !m[1] }
    page_ids = parsed.filter_map { |m| m[2].to_i if m && m[1] }
    recipes = Recipe.viewable(current_user).where(id: recipe_ids).index_by(&:id)
    pages = pickable_pages.where(id: page_ids).index_by(&:id)

    @slot_items = parsed.map { |m|
      next unless m
      next KITCHEN_CARD if m[3]

      m[1] ? pages[m[2].to_i] : recipes[m[2].to_i]
    }
    @kitchen_recipes = kitchen_recipes if @slot_items.include?(KITCHEN_CARD)
    @slot_ids = @slot_items.map { |item| item && print_slot_token(item) }
    @primary = @slot_items.find { |item| item.is_a?(Recipe) }
    @pickable = Recipe.viewable(current_user).order(Arel.sql("LOWER(title)"))
    @pickable_pages = pickable_pages.order(Arel.sql("LOWER(pages.name)"))

    render layout: "print"
  end

  # POST /recipes/:id/send_to_kitchen - opens this recipe on the household's
  # kitchen tablet, marked for the kitchen or not.
  def send_to_kitchen
    unless user_signed_in?
      return redirect_to(@recipe, alert: "Sign in to send a recipe to the kitchen.")
    end

    KitchenSend.send!(user: current_user, recipe: @recipe)
    respond_to do |format|
      format.html { redirect_to @recipe, notice: "Sent to the kitchen." }
      format.json { head :no_content }
    end
  rescue KitchenSend::Refused => e
    respond_to do |format|
      format.html { redirect_to @recipe, alert: "Couldn't send it: #{e.message}." }
      format.json { render json: { error: e.message }, status: :unprocessable_entity }
    end
  end

  def export_to_list
    list = List.find(params[:list_id])

    if @recipe.export_to_list(list)
      redirect_to @recipe, notice: "All items added to list."
    else
      redirect_to @recipe, alert: "Failed to export."
    end
  end

  private

  def pickable_pages
    Page.where(user_id: current_user.id).or(
      Page.where(id: current_user.shared_pages.select(:page_id)),
    )
  end

  # What the kitchen card's recipe picker offers: each recipe with timers, and
  # the rows it adds.
  def kitchen_recipes
    recipes = Recipe.viewable(current_user).where.not(timers: [nil, ""])
    recipes = recipes.order(Arel.sql("LOWER(title)"))
    recipes.filter_map { |recipe|
      lines = recipe.card_lines
      { title: recipe.title, lines: lines } if lines.any?
    }
  end

  def print_slot_token(item)
    return "k" if item == KITCHEN_CARD

    item.is_a?(Page) ? "p#{item.id}" : item.id
  end

  def authorize_owner
    return if @recipe.user == current_user

    redirect_to @recipe, alert: "You cannot make changes to this recipe."
  end

  def set_recipe
    if params[:friendly_id].present?
      @recipe = Recipe.find_by(friendly_url: params[:friendly_id])
      @recipe ||= Recipe.find(params[:friendly_id])
    end
  end

  def recipe_params
    params.require(:recipe).permit(
      :title,
      :description,
      :kitchen_of,
      :servings,
      :prep_time,
      :cook_time,
      :ingredients,
      :instructions,
      :notes,
      :timers,
      :tag_list,
      :public,
    )
  end
end
