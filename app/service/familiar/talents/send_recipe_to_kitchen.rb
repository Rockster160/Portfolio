Familiar::Talents.register(
  name:        :send_recipe_to_kitchen,
  summary:     "Open a recipe on the kitchen tablet: \"send the lasagna recipe to the kitchen\", " \
               "\"put the chili recipe up on the tablet\".",
  description: <<~TXT,
    Sends one of their recipes to the household's kitchen tablet, which opens
    it right away, whether or not it's one the kitchen normally shows. Use for
    "send the lasagna recipe to the kitchen", "pull up the chili recipe on the
    tablet", "put grandma's cookies on the kitchen screen".

    `recipe` is the recipe's name as they said it. One name that fits more
    than one recipe comes back with the titles; ask which they meant.
  TXT
  args:        {
    recipe: { type: :string, required: true, description: "The recipe's name as they said it" },
  },
  confirm:     ->(payload, ctx) {
    recipe = KitchenSend.find_recipe(ctx.user, payload[:recipe])
    raise KitchenSend::Refused, "there's no kitchen tablet set up" unless KitchenSend.available?(ctx.user)

    { summary: "Send #{recipe.title} to the kitchen?", resolved: { recipe_id: recipe.id } }
  },
  label:       ->(payload, _ctx) {
    "Send #{Recipe.find_by(id: payload[:recipe_id])&.title || "the recipe"} to the kitchen"
  },
  execute:     ->(payload, ctx) {
    recipe = Recipe.viewable(ctx.user).find_by(id: payload[:recipe_id])
    raise KitchenSend::Refused, "that recipe is gone" if recipe.nil?

    KitchenSend.send!(user: ctx.user, recipe: recipe)
    { title: recipe.title }
  },
  # Opening a recipe on a screen in the kitchen changes nothing anybody keeps,
  # and the × on the tablet takes it away again.
  auto:        true,
  receipt:     ->(result, _ctx) { "Sent #{result[:title]} to the kitchen 🍳" },
)
