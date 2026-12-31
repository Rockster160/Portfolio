# The household's menu (/menu): its dishes and how they pair, the week's plan
# with rolls, and the shopping the plan needs. The kitchen tablet saves and
# rolls through the same actions under /kitchen/menu. See Menu.
class MenuController < ApplicationController
  before_action :authorize_user
  rescue_from ArgumentError, with: :refused

  def show
    @board = Menu::Board.new(current_user).as_json(start: start_date)
  end

  # GET /menu/data?start=&days= - the board for a page open a while, or
  # another week.
  def data
    render json: Menu::Board.new(current_user).as_json(start: start_date, days: day_count)
  end

  # GET /menu/links - what a dish can be tied to.
  def links
    render json: Menu::Board.new(current_user).link_choices
  end

  def create_dish
    dish = Menu.dishes(current_user).new(user: Menu.owner(current_user))
    dish.sort_order = Menu.dishes(current_user).maximum(:sort_order).to_i + 1
    save_dish(dish)
  end

  def update_dish
    save_dish(dish)
  end

  def destroy_dish
    removed = dish
    Menu.dishes(current_user).find_each { |other|
      other.drop_side!(removed.id) if other.side_ids.include?(removed.id)
    }
    removed.destroy!
    Menu.changed!(current_user)
    head :no_content
  end

  # POST /menu/dishes/order - ids in the order they were dragged into.
  def order_dishes
    ids = Array(params[:ids]).map(&:to_i)
    Menu.dishes(current_user).where(id: ids).find_each { |each_dish|
      each_dish.update_column(:sort_order, ids.index(each_dish.id))
    }
    Menu.changed!(current_user)
    head :no_content
  end

  # POST /menu/roll - `scope` meal, day or week from `date`. A meal or a day
  # rolls from what's on hand; a week doesn't.
  def roll
    plan = Menu::Plan.new(current_user)
    date = parse_date(params[:date]) || Menu.today(current_user)
    energy = params.key?(:energy) ? Energy.level(params[:energy]) : Energy.current(current_user)
    case params[:scope].to_s
    when "week" then plan.roll_week!(date, energy: energy)
    when "day" then plan.roll_day!(date, energy: energy)
    else plan.roll!(date, meal_param, energy: energy)
    end
    render json: board_json
  end

  # PATCH /menu/meal - a meal chosen: from the page, or dealt from the
  # kitchen's deck. No dish clears it.
  def save_meal
    plan = Menu::Plan.new(current_user)
    date = parse_date(params[:date]) || Menu.today(current_user)
    if params[:dish_id].blank?
      plan.clear!(date, meal_param)
    else
      chosen = Menu.dishes(current_user).find(params[:dish_id])
      sides = Array(params[:side_ids])
      plan.save!(date, meal_param, dish: chosen, side_ids: sides, energy: params[:energy])
    end
    render json: board_json
  end

  # PATCH /menu/energy - today's energy, as a check-in sets it.
  def energy
    level = Energy.set!(current_user, params[:energy])
    Menu.changed!(current_user)
    render json: { energy: level }
  end

  # GET /menu/shopping?start=&days= - what the plan needs that isn't on hand.
  def shopping
    dates = start_date...(start_date + day_count)
    render json: { items: Menu::Plan.new(current_user).shopping(dates) }
  end

  # POST /menu/shopping - one of them put on its list, by a tap.
  def add_to_list
    list = Menu::Plan.new(current_user).add_to_list!(params[:name], list_id: params[:list_id])
    render json: {
      name:      params[:name].to_s.squish,
      list_id:   list.id,
      list_name: list.name,
      on_list:   true,
    }
  end

  # GET /menu/ingredients - each ingredient and whether it counts as on hand.
  def ingredients
    render json: { items: Menu::Plan.new(current_user).ingredients }
  end

  # PATCH /menu/ingredients - one marked always or never on hand, or auto.
  def mark_ingredient
    plan = Menu::Plan.new(current_user)
    plan.mark!(params[:name], params[:assume])
    render json: { items: plan.ingredients }
  end

  private

  def board_json
    Menu::Board.new(current_user).as_json(start: start_date, days: day_count, kitchen: kitchen?)
  end

  def dish
    @dish ||= Menu.dishes(current_user).find(params[:id])
  end

  def save_dish(dish)
    # Not `expect`, which filters before it requires: a save that sends only side groups, or
    # clears the meals, would come back as a bad request.
    fields = [:name, :course, :effort, :recipe_id, :meal_builder_id, :meal_item, :ingredients]
    dish_params = params.require(:dish)
    attrs = dish_params.permit(*fields, meals: []).to_h
    attrs[:side_groups] = side_groups_param if params[:dish].key?(:side_groups)
    attrs[:meals] = [] if params[:dish].key?(:meals) && params[:dish][:meals].blank?
    check_links!(attrs)
    dish.update!(attrs)
    Menu.changed!(current_user)
    render json: Menu::Board.serialize_dish(dish.reload)
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  # Groups of side ids, only the menu's own dishes. A group may arrive as a
  # JSON string from a form.
  def side_groups_param
    raw = params[:dish][:side_groups]
    raw = JSON.parse(raw) if raw.is_a?(String)
    known = Menu.dishes(current_user).pluck(:id)
    Array(raw).map { |group| Array(group).map(&:to_i) & known }.reject(&:empty?)
  end

  def check_links!(attrs)
    if attrs[:recipe_id].present?
      found = Recipe.viewable(current_user).exists?(id: attrs[:recipe_id])
      raise ArgumentError, "That recipe isn't one of the household's." unless found
    end
    return if attrs[:meal_builder_id].blank?

    builders = MealBuilder.where(user_id: current_user.chore_household_user_ids)
    found = builders.exists?(id: attrs[:meal_builder_id])
    raise ArgumentError, "That Meals page isn't one of the household's." unless found
  end

  def meal_param
    meal = params[:meal].presence&.to_sym || Menu.meal_now(current_user)
    return meal if MenuDish::MEALS.include?(meal)

    raise ArgumentError, "A meal is breakfast, lunch, dinner or snack."
  end

  def start_date
    parse_date(params[:start]) || Menu.today(current_user)
  end

  # The kitchen shows today alone; a page shows a week unless it asks.
  def day_count
    return params[:days].to_i.clamp(1, 14) if params[:days].present?

    kitchen? ? 1 : Menu::Plan::WEEK
  end

  def kitchen?
    request.path.start_with?("/kitchen")
  end

  def parse_date(value)
    Date.iso8601(value.to_s) if value.present?
  rescue Date::Error
    nil
  end

  def refused(error)
    render json: { error: error.message }, status: :unprocessable_entity
  end
end
