module Familiar
  # What the menu talents hand the model and read back from it: a day's meals
  # by name, a dish with its sides spelled out, and the dates and levels said.
  module MenuTalk
    module_function

    def date(user, said)
      return Menu.today(user) if said.blank?

      Date.iso8601(said.to_s[0, 10])
    rescue Date::Error
      raise ArgumentError, "couldn't read #{said.inspect} as a date - give it as YYYY-MM-DD"
    end

    def meal(user, said)
      return Menu.meal_now(user) if said.blank?

      meal = said.to_s.downcase.to_sym
      return meal if MenuDish::MEALS.include?(meal)

      raise ArgumentError, "a meal is breakfast, lunch, dinner or snack"
    end

    # The planned meals in `dates`, each with its dish, sides and what's
    # missing, by name.
    def days(user, dates)
      names = Menu.dishes(user).pluck(:id, :name).to_h
      Menu::Plan.new(user).days(dates).map { |day|
        meals = day[:meals].map { |row|
          {
            meal:    row[:meal],
            dish:    names[row[:dish_id]],
            sides:   row[:side_ids].map { |id| names[id] },
            missing: row[:missing].presence,
          }.compact
        }
        { date: day[:date], day: day[:label], meals: meals }
      }
    end

    def dish(dish, names)
      groups = dish.side_groups.map { |group| group.map { |id| names[id] }.compact.join(" or ") }
      {
        name:        dish.name,
        course:      dish.course,
        meals:       dish.meals.presence,
        effort:      Energy.level_name(dish.effort),
        side_groups: groups.presence,
        recipe:      dish.recipe&.title,
        meal_item:   dish.meal_item,
        calories:    dish.calories,
        ingredients: (dish.ingredients.presence if dish.recipe.nil?),
      }.compact
    end

    # "pilaf or veggies; mashed or diced potatoes" as groups of side dishes,
    # each side found by name or made new.
    def side_groups(user, said)
      said.to_s.split(";").filter_map { |group|
        names = group.split(/\s+or\s+|,|\//i).map(&:squish).compact_blank
        ids = names.map { |name| side!(user, name).id }
        ids.presence
      }
    end

    def side!(user, name)
      Menu.find_dish(user, name)
    rescue ArgumentError => e
      raise if e.message.include?("could be")

      Menu.dishes(user).create!(user: Menu.owner(user), name: name, course: :side)
    end
  end
end
