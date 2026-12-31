module Menu
  # Picks a meal: an entrée for the part of the day and one side from each of
  # its groups.
  #
  # Each dish is weighed by how far its effort sits from the energy, on a bell
  # curve: with an energy set it's nearly always that level, and with none it's
  # medium with high and low now and then. With the pantry on, every missing
  # ingredient makes a choice much less likely, so what's on hand wins unless
  # nothing is. Entrées already on the plan nearby weigh less.
  class Roller
    SPREAD_SET = 0.4
    SPREAD_UNSET = 0.6
    MISSING_WEIGHT = 0.15
    REPEAT_WEIGHT = 0.05

    Pick = Data.define(:dish, :sides, :missing) {
      def side_ids = sides.map(&:id)
    }

    def initialize(user, energy: nil, pantry: true, random: Random.new)
      @user = user
      @energy = Energy.level(energy)
      @pantry = pantry
      @random = random
      @dishes = Menu.dishes(user).includes(:recipe, :meal_builder).to_a
      @by_id = @dishes.index_by(&:id)
      @ingredients = Ingredients.new(user)
    end

    def entrees(meal)
      @dishes.select { |dish| dish.entree? && dish.meals.include?(meal.to_s) }
    end

    # Nil when the menu has no entrée for the meal. `avoid` is entrée ids
    # already planned near it.
    def roll(meal, avoid: [])
      choices = entrees(meal).map { |dish|
        sides = dish.side_groups.filter_map { |group| pick_side(group) }
        missing = @pantry ? @ingredients.missing([dish, *sides]) : []
        weight = effort_weight(dish) * (MISSING_WEIGHT**missing.length)
        weight *= REPEAT_WEIGHT if avoid.include?(dish.id)
        [Pick.new(dish: dish, sides: sides, missing: missing), weight]
      }
      weighted(choices)
    end

    # How many different plates a roll could give the meal, and the plate itself
    # when there's only one, so a roll that can't change anything can say so.
    def plates(meal)
      dishes = entrees(meal)
      count = dishes.sum { |dish|
        dish.side_groups.map { |group| side_options(group).length }.reject(&:zero?).inject(1, :*)
      }
      return { count: count, only: nil } unless count == 1

      sides = dishes.first.side_groups.filter_map { |group| side_options(group).first }
      { count: count, only: { dish_id: dishes.first.id, side_ids: sides.map(&:id) } }
    end

    # The same entrée with its sides rolled again.
    def roll_sides(dish)
      sides = dish.side_groups.filter_map { |group| pick_side(group) }
      missing = @pantry ? @ingredients.missing([dish, *sides]) : []
      Pick.new(dish: dish, sides: sides, missing: missing)
    end

    private

    def side_options(group) = Array(group).filter_map { |id| @by_id[id.to_i] }

    def pick_side(group)
      choices = side_options(group).map { |side|
        weight = effort_weight(side)
        weight *= MISSING_WEIGHT**@ingredients.missing([side]).length if @pantry
        [side, weight]
      }
      weighted(choices)
    end

    def effort_weight(dish)
      target = @energy || Energy::UNSET
      spread = @energy ? SPREAD_SET : SPREAD_UNSET
      Math.exp(-((dish.effort - target)**2) / (2.0 * (spread**2)))
    end

    def weighted(choices)
      total = choices.sum(&:last)
      return choices.first&.first if total <= 0

      point = @random.rand * total
      choices.each { |choice, weight|
        point -= weight
        return choice if point <= 0
      }
      choices.last.first
    end
  end
end
