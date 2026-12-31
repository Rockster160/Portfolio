module Menu
  # Everything a menu screen draws from: the dishes, today's plan, the energy,
  # and for the kitchen a deck of rolls ready to deal.
  class Board
    def initialize(user)
      @user = user
      @plan = Plan.new(user)
    end

    def self.routes = Rails.application.routes.url_helpers

    def self.serialize_dish(dish)
      {
        id:              dish.id,
        name:            dish.name,
        course:          dish.course,
        meals:           dish.meals,
        effort:          dish.effort,
        side_groups:     dish.side_groups,
        recipe_id:       dish.recipe_id,
        recipe_title:    dish.recipe&.title,
        recipe_url:      (dish.recipe && routes.recipe_path(dish.recipe)),
        meal_builder_id: dish.meal_builder_id,
        meal_item:       dish.meal_item,
        calories:        dish.calories,
        ingredients:     dish.ingredients.to_s,
        sort_order:      dish.sort_order,
      }
    end

    def dishes
      scope = Menu.dishes(@user).includes(:recipe, :meal_builder)
      scope.map { |dish| self.class.serialize_dish(dish) }
    end

    def today = Menu.today(@user)

    # The page's board: the dishes, and the days from `start`.
    def as_json(start: today, days: Plan::WEEK, kitchen: false)
      dates = start...(start + days)
      {
        today:     today.iso8601,
        meal_now:  Menu.meal_now(@user),
        meals:     Menu.meals_in_use(@user),
        all_meals: MenuDish::MEALS,
        courses:   MenuDish::COURSES,
        energy:    Energy.current(@user),
        energies:  Energy.choices,
        dishes:    dishes,
        days:      @plan.days(dates),
        plates:    plates,
        deck:      (@plan.deck if kitchen),
      }.compact
    end

    # Per meal in use, how many plates a roll could give and the one plate when
    # that's all there is.
    def plates
      roller = Roller.new(@user, pantry: false)
      Menu.meals_in_use(@user).index_with { |meal| roller.plates(meal) }
    end

    # The kitchen's part: today only, with the deck.
    def kitchen
      as_json(days: 1, kitchen: true)
    end

    # Choices for a dish's links: the household's recipes, and the items on
    # its Meals pages.
    def link_choices
      recipes = Recipe.viewable(@user).where(user_id: @user.chore_household_user_ids).order(:title)
      builders = MealBuilder.where(user_id: @user.chore_household_user_ids).order(:id)
      {
        recipes:  recipes.to_a.uniq(&:id).map { |recipe|
          { id: recipe.id, title: recipe.title.to_s }
        },
        builders: builders.map { |builder|
          items = builder.items.map { |item| { name: item[:name], cal: item[:cal].to_i } }
          { id: builder.id, name: builder.name, items: items }
        },
      }
    end
  end
end
