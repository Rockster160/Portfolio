# Sends a recipe to the household's kitchen tablet, which opens it whether or
# not it's marked for the kitchen.
#
# The send is held on each kitchen page (its timer page's `meta`) until a
# kitchen screen takes it, and broadcast so an open one takes it at once. Once
# taken it lives on the tablet alone, in the page's session: it stays through
# reloads and deploys, and goes with a restart, a page that lost its memory, or
# the × on the recipe. A held send is never handed out twice, so a tablet that
# restarts doesn't bring back a recipe that was cooked and closed.
module KitchenSend
  # A send nobody's kitchen has taken by then is dropped: a recipe turning up
  # hours later, long after the cooking, would only be in the way.
  HELD_FOR = 12.hours
  # The most a kitchen page holds, newest kept.
  HELD_MOST = 10

  class Refused < StandardError; end

  module_function

  # Every kitchen page in the sender's household: whoever's signed in on the
  # tablet, a recipe sent from either phone reaches it.
  def kitchens_for(user)
    TimerPage.where(user_id: user.chore_household_user_ids, slug: KitchenBoard::PAGE_SLUG)
  end

  def available?(user)
    kitchens_for(user).exists?
  end

  # The recipe as the tablet draws it, who sent it and when, under a key the
  # tablet answers with once it has it.
  def send!(user:, recipe:)
    raise Refused, "that recipe isn't one you can see" unless Recipe.viewable(user).exists?(id: recipe.id)

    kitchens = kitchens_for(user).to_a
    raise Refused, "there's no kitchen tablet set up" if kitchens.empty?

    sent = {
      key:     SecureRandom.uuid,
      recipe:  KitchenBoard.serialize_recipe(recipe),
      from:    user.first_name.presence || user.username,
      sent_at: Time.current.iso8601,
    }
    kitchens.each { |page|
      hold!(page, sent)
      MonitorChannel.broadcast_to(page.user, { id: :kitchen, channel: :kitchen, data: { sent: sent } })
    }
    sent
  end

  # The one recipe a spoken name means, among those the person can see: the
  # title itself, else the titles containing it, else the titles holding every
  # word of it. "the lasagna recipe" and "lasagna" find the same one.
  def find_recipe(user, name)
    wanted = name.to_s.downcase.gsub(/\b(the|my|our|recipe|for)\b/, " ").squish
    raise Refused, "which recipe?" if wanted.blank?

    recipes = Recipe.viewable(user).to_a.uniq(&:id)
    title = ->(recipe) { recipe.title.to_s.downcase.squish }
    words = wanted.split
    found = recipes.select { |recipe| title.call(recipe) == wanted }
    found = recipes.select { |recipe| title.call(recipe).include?(wanted) } if found.empty?
    found = recipes.select { |recipe| words.all? { |word| title.call(recipe).include?(word) } } if found.empty?

    raise Refused, "no recipe matching #{name.to_s.strip.inspect}" if found.empty?
    return found.first if found.one?

    titles = found.map(&:title).sort_by(&:downcase).first(5)
    raise Refused, "more than one recipe matches: #{titles.join(", ")}"
  end

  # What a kitchen page still holds, oldest first.
  def pending(page)
    held(page).select { |sent| Time.zone.parse(sent["sent_at"].to_s)&.after?(HELD_FOR.ago) }
  end

  # The tablet has it; nobody else is handed it again.
  def taken!(page, key)
    page.with_lock {
      kept = held(page).reject { |sent| sent["key"] == key }
      page.update!(meta: page.meta.to_h.merge("sent_recipes" => kept))
    }
  end

  def held(page)
    Array(page.meta.to_h["sent_recipes"])
  end

  # `with_lock` reloads the page first, so two sends at once both land.
  def hold!(page, sent)
    page.with_lock {
      kept = pending(page) + [sent.deep_stringify_keys]
      page.update!(meta: page.meta.to_h.merge("sent_recipes" => kept.last(HELD_MOST)))
    }
  end
end
