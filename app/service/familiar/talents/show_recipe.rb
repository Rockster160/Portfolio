Familiar::Talents.register(
  name:        :show_recipe,
  summary:     "Read one of their recipes (ingredients, steps, times, temperatures, notes), or " \
               "find which recipes they have: \"what goes in the chili\", \"how long do the " \
               "cookies bake\".",
  description: <<~TXT,
    Reads a recipe of theirs or the household's. Use for "what's in the
    lasagna recipe", "how long do I bake the cookies", "what temperature for
    the pizza", "do we have a recipe for pancakes", "what recipes are tagged
    breakfast".

    `recipe` is its name as they said it; one name that fits more than one
    comes back with the titles. Leave it off and give `tag` (or nothing) for
    the titles and tags of their recipes. Answer from what comes back, in
    their recipe's own words.
  TXT
  args:        {
    recipe: { type: :string, required: false, description: "The recipe's name as they said it" },
    tag:    { type: :string, required: false, description: "Only recipes with this tag, when listing" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Read a recipe", resolved: {} } },
  label:       ->(payload, _ctx) {
    payload[:recipe].present? ? "Read #{payload[:recipe]}" : "Read the recipes"
  },
  execute:     ->(payload, ctx) {
    if payload[:recipe].blank?
      recipes = Recipe.viewable(ctx.user).order(:title).to_a.uniq(&:id)
      tag = payload[:tag].to_s.squish.downcase
      if tag.present?
        recipes = recipes.select { |recipe| recipe.tags.map(&:downcase).include?(tag) }
      end
      listed = recipes.map { |recipe| { title: recipe.title, tags: recipe.tags.presence }.compact }
      next { recipes: listed }
    end

    recipe = KitchenSend.find_recipe(ctx.user, payload[:recipe])
    {
      title:        recipe.title,
      description:  recipe.description.presence,
      servings:     recipe.servings.presence,
      prep_time:    recipe.prep_time.presence,
      cook_time:    recipe.cook_time.presence,
      tags:         recipe.tags.presence,
      ingredients:  recipe.ingredients.to_s.strip,
      instructions: recipe.instructions.to_s.strip,
      timers:       recipe.timers.presence,
      notes:        recipe.notes.presence,
      on_kitchen:   KitchenBoard.kitchen_tagged?(recipe.tags),
    }.compact
  },
)
