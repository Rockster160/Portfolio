Familiar::Talents.register(
  name:        :edit_menu_dish,
  summary:     "Add, change or remove a dish on the household's menu (an entrée, side, " \
               "dessert), its effort, meals, recipe, and which sides go with it.",
  description: <<~TXT,
    The household's Menu holds the dishes they cook. An entrée is what a meal
    is built on; sides, desserts and drinks go with entrées. A side is a dish
    of its own, so one "Veggies" can go with several entrées.

    An entrée's `sides` are groups: every group goes with it, and each group
    is "one of these". Write groups separated by `;` and the choices in a
    group by "or": "pilaf or veggies; mashed potatoes or diced potatoes" is
    (pilaf or veggies) AND (mashed or diced potatoes). A side not on the menu
    yet is added as one. `sides` replaces the groups; `add_sides` adds one
    group to those it has.

    `effort` is the energy it takes to make: #{Energy.sentence}. `meals` is
    which meals it's for, comma-separated (breakfast, lunch, dinner, snack);
    a new entrée is for dinner when left off. `recipe` ties it to one of
    their recipes by name, so its ingredients come from the recipe.
    `ingredients` is one per line for a dish with no recipe. `meal_item` is
    the item on a Meals page it's logged as, for calories.

    `action` add for a new dish, change for one on the menu (by `name`, with
    `new_name` to rename it), remove to take it off. Pass only what they said.
  TXT
  feature:     :lists,
  args:        {
    action:      { type: :enum, required: true, values: %i[add change remove], description: "What to do" },
    name:        { type: :string, required: true, description: "The dish, as it is (or will be) on the menu" },
    new_name:    { type: :string, required: false, description: "change: its new name" },
    course:      { type: :enum, required: false, values: MenuDish::COURSES, description: "entree, side, dessert or drink; entree when adding and left off" },
    effort:      { type: :enum, required: false, values: Energy::LEVELS.values, description: "Energy it takes to make" },
    meals:       { type: :string, required: false, description: "Meals it's for, comma-separated" },
    sides:       { type: :string, required: false, description: "Side groups: `;` between groups, \"or\" between choices. Replaces them" },
    add_sides:   { type: :string, required: false, description: "One more side group: choices joined by \"or\"" },
    recipe:      { type: :string, required: false, description: "One of their recipes, by name" },
    ingredients: { type: :string, required: false, description: "One per line, for a dish with no recipe" },
    meal_item:   { type: :string, required: false, description: "The Meals page item it's logged as" },
  },
  confirm:     ->(payload, ctx) {
    user = ctx.user
    action = payload[:action].to_sym
    name = payload[:name].to_s.squish
    raise ArgumentError, "which dish?" if name.blank?

    resolved = { action: action, name: name }
    if action == :add
      exists = Menu.dishes(user).exists?(["LOWER(name) = ?", name.downcase])
      raise ArgumentError, "#{name} is already on the menu - change it instead" if exists
    else
      dish = Menu.find_dish(user, name)
      resolved.merge!(dish_id: dish.id, name: dish.name)
    end
    if payload[:recipe].present?
      recipe = KitchenSend.find_recipe(user, payload[:recipe])
      resolved[:recipe_id] = recipe.id
    end
    if payload[:meal_item].present?
      builder = MealBuilder.where(user_id: user.chore_household_user_ids).order(:id).find { |meals|
        meals.items.any? { |item| item[:name].to_s.casecmp?(payload[:meal_item].to_s.squish) }
      }
      raise ArgumentError, "no Meals page has #{payload[:meal_item].inspect}" if builder.nil?

      resolved[:meal_builder_id] = builder.id
    end
    verb = { add: "Add", change: "Change", remove: "Remove" }[action]
    { summary: "#{verb} #{resolved[:name]}", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    verb = { add: "Add", change: "Change", remove: "Remove" }[payload[:action].to_sym]
    { title: "#{verb} #{payload[:name]}", sub: "🍽️ Menu" }
  },
  level:       2,
  execute:     ->(payload, ctx) {
    user = ctx.user
    action = payload[:action].to_sym
    if action == :remove
      dish = Menu.dishes(user).find(payload[:dish_id])
      Menu.dishes(user).find_each { |other|
        other.drop_side!(dish.id) if other.side_ids.include?(dish.id)
      }
      dish.destroy!
      Menu.changed!(user)
      next { removed: dish.name }
    end

    dish = (
      if action == :add
        Menu.dishes(user).new(user: Menu.owner(user), name: payload[:name])
      else
        Menu.dishes(user).find(payload[:dish_id])
      end
    )
    dish.name = payload[:new_name].to_s.squish if payload[:new_name].present?
    dish.course = payload[:course] if payload[:course].present?
    dish.effort = Energy.level(payload[:effort]) if payload[:effort].present?
    dish.meals = payload[:meals].to_s.split(",").map(&:squish) if payload[:meals].present?
    dish.recipe_id = payload[:recipe_id] if payload[:recipe_id]
    dish.ingredients = payload[:ingredients] if payload[:ingredients].present?
    if payload[:meal_builder_id]
      dish.meal_builder_id = payload[:meal_builder_id]
      dish.meal_item = payload[:meal_item]
    end
    if payload[:sides].present?
      dish.side_groups = Familiar::MenuTalk.side_groups(user, payload[:sides])
    end
    if payload[:add_sides].present?
      dish.side_groups += Familiar::MenuTalk.side_groups(user, payload[:add_sides]).first(1)
    end
    dish.sort_order = Menu.dishes(user).maximum(:sort_order).to_i + 1 if dish.new_record?
    dish.save!
    Menu.changed!(user)
    names = Menu.dishes(user).pluck(:id, :name).to_h
    { dish: Familiar::MenuTalk.dish(dish.reload, names) }
  },
  receipt:     ->(result, _ctx) {
    next "Took #{result[:removed]} off the menu" if result[:removed]

    dish = result[:dish]
    ["🍽️ #{dish[:name]}", *Array(dish[:side_groups]).map { |group| "with #{group}" }].join(" ")
  },
)
