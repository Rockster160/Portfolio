# The household's menu: the dishes it cooks and the meals planned from them.
# One menu per household, kept under its first member, so everyone in it edits
# and rolls the same one and every kitchen shows it.
module Menu
  module_function

  # Where each part of the day starts, in minutes after midnight. The meal
  # shown "now" is the first one in use at or after the current part.
  MEAL_STARTS = { breakfast: 0, lunch: (10 * 60) + 30, dinner: 15 * 60 }.freeze

  def owner(user)
    ids = user.chore_household_user_ids
    ids.min == user.id ? user : User.find(ids.min)
  end

  def dishes(user)
    MenuDish.where(user: owner(user)).ordered
  end

  def meals(user)
    MenuMeal.where(user: owner(user))
  end

  # The meals the menu has entrées for, in the day's order. Dinner when none
  # do yet, so a new menu still has a meal to plan.
  def meals_in_use(user)
    used = dishes(user).where(course: :entree).pluck(:meals).flatten.map(&:to_sym)
    found = MenuDish::MEALS.select { |meal| used.include?(meal) && meal != :snack }
    found.presence || [:dinner]
  end

  def today(user)
    ChoreDay.current(user)
  end

  # The meal to show at this time of day: the one whose part of the day it is,
  # or the next one the menu has, or the last when the day's are behind it.
  def meal_now(user, at: Time.current)
    local = at.in_time_zone(ChoreDay.user_zone(user))
    minutes = (local.hour * 60) + local.min
    now = MEAL_STARTS.keys.reverse.find { |meal| minutes >= MEAL_STARTS[meal] }
    in_use = meals_in_use(user)
    later = in_use.find { |meal| MEAL_STARTS.keys.index(meal) >= MEAL_STARTS.keys.index(now) }
    later || in_use.last
  end

  # The dish its name says, an exact match first, then one starting with it,
  # then one containing it. Raises naming the candidates when it's not one.
  def find_dish(user, name, course: nil)
    said = name.to_s.squish.downcase
    raise ArgumentError, "Which dish?" if said.empty?

    scope = dishes(user)
    scope = scope.where(course: course) if course.present?
    all = scope.to_a
    found = all.select { |dish| dish.name.downcase == said }
    found = all.select { |dish| dish.name.downcase.start_with?(said) } if found.empty?
    found = all.select { |dish| dish.name.downcase.include?(said) } if found.empty?
    quoted = name.to_s.squish.inspect
    raise ArgumentError, "No dish on the menu is called #{quoted}." if found.empty?

    if found.many?
      names = found.map(&:name).to_sentence(last_word_connector: " or ")
      raise ArgumentError, "#{quoted} could be #{names}."
    end

    found.first
  end

  # Every open kitchen and menu page in the household fetches again.
  def changed!(user)
    ids = user.chore_household_user_ids
    KitchenBoard.changed!(ids)
    message = { id: :menu, channel: :menu, data: { changed: true } }
    User.where(id: ids).find_each { |member| MonitorChannel.broadcast_to(member, message) }
  end
end
