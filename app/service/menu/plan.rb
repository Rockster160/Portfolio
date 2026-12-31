module Menu
  # The planned meals, rolled and read. A day or a single meal is rolled
  # from what's on hand; a week ignores the pantry, and its shopping list says
  # what to get.
  class Plan
    WEEK = 7
    # Rolls held for the kitchen per meal and energy, so a roll there is
    # instant and works with no server.
    DECK_SIZE = 6

    attr_reader :user

    def initialize(user)
      @user = user
      @owner = Menu.owner(user)
    end

    def meals_on(dates)
      Menu.meals(user).where(date: dates).includes(:dish).to_a
    end

    def meal(date, meal)
      Menu.meals(user).find_by(date: date, meal: meal)
    end

    # One meal rolled again. The day's other entrées are avoided, and with
    # `pantry` what's on hand wins.
    def roll!(date, meal, energy: Energy.current(user), pantry: true, roller: nil)
      roller ||= Roller.new(user, energy: energy, pantry: pantry)
      near = meals_on((date - 2)..(date + 2)).reject { |row|
        row.date == date && row.meal_sym == meal.to_sym
      }
      pick = roller.roll(meal, avoid: near.map(&:dish_id))
      return clear!(date, meal) if pick.nil?

      save!(date, meal, dish: pick.dish, side_ids: pick.side_ids, energy: energy)
    end

    def roll_day!(date, energy: Energy.current(user), pantry: true)
      roller = Roller.new(user, energy: energy, pantry: pantry)
      Menu.meals_in_use(user).map { |meal|
        roll!(date, meal, energy: energy, pantry: pantry, roller: roller)
      }
    end

    # Every meal of the week from `start`, without the pantry: the week is
    # what gets shopped for.
    def roll_week!(start, energy: nil)
      roller = Roller.new(user, energy: energy, pantry: false)
      (start...(start + WEEK)).flat_map { |date|
        Menu.meals_in_use(user).map { |meal|
          roll!(date, meal, energy: energy, pantry: false, roller: roller)
        }
      }
    end

    # A meal chosen rather than rolled: picked on a page, said to Byte, or
    # taken from the kitchen's deck.
    def save!(date, meal, dish:, side_ids: [], energy: nil)
      row = Menu.meals(user).find_or_initialize_by(date: date, meal: meal.to_s)
      allowed = dish ? dish.side_ids : []
      chosen = Array(side_ids).map(&:to_i) & allowed
      row.update!(dish: dish, side_ids: chosen, energy: Energy.level(energy))
      Menu.changed!(user)
      row
    end

    def clear!(date, meal)
      Menu.meals(user).where(date: date, meal: meal.to_s).destroy_all
      Menu.changed!(user)
      nil
    end

    # Each day's meals, every meal in use present, rolled or not.
    def days(dates, ingredients: Ingredients.new(user))
      rows = meals_on(dates).index_by { |row| [row.date, row.meal_sym] }
      sides = MenuDish.where(id: rows.values.flat_map(&:side_ids)).index_by(&:id)
      dates.map { |date|
        {
          date:  date.iso8601,
          label: date.strftime("%a %b %-d"),
          meals: Menu.meals_in_use(user).map { |meal|
            serialize_meal(date, meal, rows[[date, meal]], sides, ingredients)
          },
        }
      }
    end

    def serialize_meal(date, meal, row, sides, ingredients)
      dish = row&.dish
      chosen = Array(row&.side_ids).filter_map { |id| sides[id] }
      {
        date:     date.iso8601,
        meal:     meal,
        dish_id:  dish&.id,
        side_ids: chosen.map(&:id),
        energy:   row&.energy,
        missing:  dish ? ingredients.missing([dish, *chosen]) : [],
      }
    end

    # Rolls ready for the kitchen, per meal in use and energy (`unset`, 1-3),
    # each with what it's missing.
    def deck
      Menu.meals_in_use(user).to_h { |meal|
        levels = [nil, *Energy::LEVELS.keys].to_h { |level|
          roller = Roller.new(user, energy: level, pantry: true)
          rolls = Array.new(DECK_SIZE) { roller.roll(meal) }.compact.map { |pick|
            { dish_id: pick.dish.id, side_ids: pick.side_ids, missing: pick.missing }
          }
          [level || :unset, rolls]
        }
        [meal, levels]
      }
    end

    # What the planned meals in `dates` need that isn't on hand, each once,
    # with the dishes needing it, the list it would go on, and whether it's
    # already there.
    def shopping(dates)
      ingredients = Ingredients.new(user)
      rows = meals_on(dates).select(&:dish)
      sides = MenuDish.where(id: rows.flat_map(&:side_ids)).includes(:recipe).index_by(&:id)
      needed = {}
      rows.each { |row|
        [row.dish, *row.side_ids.filter_map { |id| sides[id] }].each { |dish|
          ingredients.missing([dish]).each { |name|
            entry = needed[name.downcase] ||= { name: name, dishes: [] }
            entry[:dishes] |= [dish.name]
          }
        }
      }
      needed.values.map { |entry|
        list = ingredients.list_for(entry[:name])
        on_list = list.present? && list.list_items.by_formatted_name(entry[:name]).present?
        entry.merge(list_id: list&.id, list_name: list&.name, on_list: on_list)
      }
    end

    # Every ingredient the dishes use, once each, with the dishes using it and
    # whether it counts as on hand, then any mark no dish uses yet. `assume` is
    # the ingredient's own mark, :auto with none.
    def ingredients
      checker = Ingredients.new(user)
      found = {}
      # In the menu's own order, so each ingredient names its dishes as the page lists them.
      Menu.dishes(user).includes(:recipe).each { |dish| # rubocop:disable Rails/FindEach
        dish.ingredient_lines.each { |line|
          name = Ingredients.name_of(line)
          next if name.blank?

          entry = found[name.downcase] ||= { name: name, dishes: [] }
          entry[:dishes] |= [dish.name]
        }
      }
      checker.marks.each { |mark| found[mark.name.downcase] ||= { name: mark.name, dishes: [] } }
      own = checker.marks.index_by { |mark| mark.name.downcase }
      found.sort.map { |key, entry|
        entry.merge(checker.status(entry[:name]), assume: own[key]&.assume_sym || :auto)
      }
    end

    # Marks an ingredient always or never on hand, or takes its mark off with
    # :auto.
    def mark!(name, assume)
      name = name.to_s.squish
      raise ArgumentError, "Which ingredient?" if name.blank?
      unless [*MenuIngredient::ASSUMES, :auto].include?(assume.to_s.to_sym)
        raise ArgumentError, "An ingredient is always, never or auto."
      end

      scope = MenuIngredient.where(user: @owner)
      mark = scope.where("LOWER(name) = ?", name.downcase).first
      if assume.to_s == "auto"
        mark&.destroy!
      elsif mark
        mark.update!(assume: assume)
      else
        scope.create!(name: name, assume: assume)
      end
      Menu.changed!(user)
    end

    # Puts one missing ingredient on its list, as a tap asked.
    def add_to_list!(name, list_id: nil)
      ingredients = Ingredients.new(user)
      list = list_id.present? ? user.lists.find_by(id: list_id) : ingredients.list_for(name)
      raise ArgumentError, "There's no Pantry or grocery list to add it to." if list.nil?

      list.ensure_item(name.to_s.squish)
      list
    end
  end
end
