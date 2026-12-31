Familiar::Talents.register(
  name:        :show_menu,
  summary:     "Read the household's meal plan (what's for dinner, this week's meals, what to " \
               "buy for them) or its menu of dishes and which sides go with what.",
  description: <<~TXT,
    Read the household's Menu: the meals planned per day, and the dishes they
    cook. Use for "what's for dinner", "what are we having this week", "what
    do we need to buy for this week's meals", "what sides go with the
    salmon", "what's on our menu".

    `days` is how many days from `date` (YYYY-MM-DD, today when left off) to
    read: 1 for a day, 7 for a week. A meal with no dish yet hasn't been
    rolled. `missing` on a meal is what it needs that isn't on hand. With
    `shopping` the answer also lists everything the planned days need that
    isn't on hand, and the list each would go on - add one only when they
    ask, with add_list_item. With `dishes` it lists every dish instead: its
    course, the meals it's for, the effort it takes, and its side groups
    (each group is "one of these", and every group applies).
  TXT
  feature:     :lists,
  args:        {
    date:     { type: :string, required: false, description: "First day, YYYY-MM-DD; today when left off" },
    days:     { type: :integer, required: false, description: "How many days to read, 1-14; 1 when left off" },
    shopping: { type: :boolean, required: false, description: "True to also list what the planned days need to buy" },
    dishes:   { type: :boolean, required: false, description: "True to list the dishes and their sides instead of the plan" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Read the menu", resolved: {} } },
  label:       ->(payload, _ctx) {
    payload[:dishes] ? "Read the menu's dishes" : "Read the meal plan"
  },
  execute:     ->(payload, ctx) {
    user = ctx.user
    if payload[:dishes]
      dishes = Menu.dishes(user).includes(:recipe, :meal_builder).to_a
      names = dishes.to_h { |dish| [dish.id, dish.name] }
      next {
        dishes: dishes.map { |dish| Familiar::MenuTalk.dish(dish, names) },
        energy: Energy.level_name(Energy.current(user)),
      }
    end

    start = Familiar::MenuTalk.date(user, payload[:date])
    dates = start...(start + payload[:days].to_i.clamp(1, 14))
    shopping = Menu::Plan.new(user).shopping(dates) if payload[:shopping]
    {
      energy:   Energy.level_name(Energy.current(user)),
      days:     Familiar::MenuTalk.days(user, dates),
      shopping: shopping&.map { |item| item.slice(:name, :dishes, :list_name, :on_list) },
    }.compact
  },
)
