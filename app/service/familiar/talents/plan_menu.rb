Familiar::Talents.register(
  name:        :plan_menu,
  summary:     "Roll or choose meals on the household's meal plan: \"pick something else for " \
               "dinner\", \"plan the week\", \"let's do steak tonight with pilaf\".",
  description: <<~TXT,
    Changes the household's meal plan. Rolling picks an entrée for the meal
    and one side from each of its side groups, by energy: a low-energy day
    gets easy dishes. A meal or a day is rolled from what's on hand in the
    Pantry; a week isn't, and show_menu with `shopping` says what to buy.

    - "something else for dinner", "reroll lunch": `scope` meal.
    - "plan today's meals", "roll the whole day": `scope` day.
    - "plan the week", "new menu for the week": `scope` week (7 days from `date`).
    - "let's do steak tonight", "salmon with pilaf for dinner Friday": `dish`
      with the entrée, and `sides` when they named any; the rest are rolled.

    `date` is YYYY-MM-DD, today when left off. `meal` is breakfast, lunch,
    dinner or snack, the one for this time of day when left off. `energy`
    (#{Energy.sentence}) only when they said how they feel for THIS; today's
    energy is used otherwise.
  TXT
  feature:     :lists,
  args:        {
    scope:  { type: :enum, required: false, values: %i[meal day week], description: "What to roll; meal when left off" },
    date:   { type: :string, required: false, description: "The day (or the week's first), YYYY-MM-DD; today when left off" },
    meal:   { type: :enum, required: false, values: MenuDish::MEALS, description: "The meal, for scope meal" },
    dish:   { type: :string, required: false, description: "An entrée they chose, by name, instead of rolling one" },
    sides:  { type: :string, required: false, description: "Sides they chose for it, comma-separated" },
    energy: { type: :enum, required: false, values: Energy::LEVELS.values, description: "Only when they said it for this" },
  },
  confirm:     ->(payload, ctx) {
    user = ctx.user
    date = Familiar::MenuTalk.date(user, payload[:date])
    meal = Familiar::MenuTalk.meal(user, payload[:meal])
    resolved = { date: date.iso8601, meal: meal, scope: (payload[:scope] || :meal).to_sym }
    if payload[:dish].present?
      dish = Menu.find_dish(user, payload[:dish], course: :entree)
      sides = payload[:sides].to_s.split(",").map(&:squish).compact_blank.map { |name|
        side = Menu.find_dish(user, name)
        next side.id if dish.side_ids.include?(side.id)

        raise ArgumentError, "#{side.name} isn't one of #{dish.name}'s sides"
      }
      resolved.merge!(scope: :meal, dish_id: dish.id, side_ids: sides)
    end
    entrees = Menu.dishes(user).where(course: :entree)
    raise ArgumentError, "the menu has no entrées yet" if entrees.none?

    { summary: "Plan #{resolved[:scope]}", resolved: resolved }
  },
  label:       ->(payload, ctx) {
    date = Date.iso8601(payload[:date].to_s)
    day = date == Menu.today(ctx.user) ? "today" : date.strftime("%a %b %-d")
    case payload[:scope].to_sym
    when :week then "Plan the week from #{day}"
    when :day then "Plan #{day}'s meals"
    else "Plan #{payload[:meal]} #{day}"
    end
  },
  level:       2,
  execute:     ->(payload, ctx) {
    user = ctx.user
    plan = Menu::Plan.new(user)
    date = Date.iso8601(payload[:date].to_s)
    meal = payload[:meal].to_sym
    energy = payload[:energy].present? ? Energy.level(payload[:energy]) : Energy.current(user)
    if payload[:dish_id]
      dish = Menu.dishes(user).find(payload[:dish_id])
      chosen = Array(payload[:side_ids]).map(&:to_i)
      # Groups they named a side from keep it; the others are rolled.
      rolled = Menu::Roller.new(user, energy: energy).roll_sides(dish).side_ids
      groups = dish.side_groups.map { |group| group.map(&:to_i) }
      sides = groups.each_with_index.filter_map { |group, index|
        (chosen & group).first || rolled[index]
      }
      plan.save!(date, meal, dish: dish, side_ids: sides, energy: energy)
      next { days: Familiar::MenuTalk.days(user, date..date) }
    end

    case payload[:scope].to_sym
    when :week
      plan.roll_week!(date, energy: payload[:energy].present? ? energy : nil)
      next { days: Familiar::MenuTalk.days(user, date...(date + Menu::Plan::WEEK)) }
    when :day then plan.roll_day!(date, energy: energy)
    else plan.roll!(date, meal, energy: energy)
    end
    { days: Familiar::MenuTalk.days(user, date..date) }
  },
  receipt:     ->(result, _ctx) {
    meals = Array(result[:days]).flat_map { |day| day[:meals] }.select { |row| row[:dish] }
    next "Planned #{meals.length} meals 🎲" if meals.length > 3

    plates = meals.map { |row| [row[:dish], *row[:sides]].join(" + ") }
    plates.join(", ").presence || "Nothing to plan"
  },
)
