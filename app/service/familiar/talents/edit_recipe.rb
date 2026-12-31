Familiar::Talents.register(
  name:        :edit_recipe,
  summary:     "Save a new recipe of theirs or change one (ingredients, steps, timers, tags, " \
               "notes), or tag it. Not for reading one.",
  description: <<~TXT,
    Saves a recipe they told you, or changes one they have. Write it in
    THEIR words: one `*` line per step, plain and literal (what to do, with
    what, and what to look for), stove heat as dial numbers when they gave
    them, and every amount in the ingredients ("1 tbsp Butter"). Never fill
    a gap with a guessed version of the dish or add flourish; ask instead.

    `ingredients` is one per line. `instructions` is the steps. `timers` is
    one per line like "Bake: 425° 15m", which the kitchen tablet turns into
    timer buttons. `tags` is comma-separated and REPLACES the tags; the
    "kitchen" tag is what puts it on the kitchen tablet (edit_kitchen does
    that too). A field left off keeps what it has.

    `action` add for a new recipe (`recipe` is its title), change for one of
    theirs (`recipe` as they said it, `title` to rename it).
  TXT
  args:        {
    action:       { type: :enum, required: true, values: %i[add change], description: "add or change" },
    recipe:       { type: :string, required: true, description: "The recipe: its title when adding, as they said it when changing" },
    title:        { type: :string, required: false, description: "change: its new title" },
    ingredients:  { type: :string, required: false, description: "One per line, with amounts" },
    instructions: { type: :string, required: false, description: "The steps, one `*` line each" },
    timers:       { type: :string, required: false, description: "One per line, like \"Bake: 425° 15m\"" },
    tags:         { type: :string, required: false, description: "Comma-separated; replaces the tags" },
    servings:     { type: :string, required: false, description: "How many it serves" },
    prep_time:    { type: :string, required: false, description: "Prep time, like \"10m\"" },
    cook_time:    { type: :string, required: false, description: "Cook time, like \"25m\"" },
    notes:        { type: :string, required: false, description: "Anything else worth keeping" },
  },
  confirm:     ->(payload, ctx) {
    user = ctx.user
    if payload[:action].to_sym == :add
      title = payload[:recipe].to_s.squish
      raise ArgumentError, "a recipe needs a title" if title.blank?

      next { summary: "Save #{title}", resolved: { title_now: title } }
    end

    recipe = KitchenSend.find_recipe(user, payload[:recipe])
    unless user.chore_household_user_ids.include?(recipe.user_id)
      raise ArgumentError, "#{recipe.title} isn't the household's to change"
    end

    resolved = { recipe_id: recipe.id, title_now: recipe.title }
    { summary: "Change #{recipe.title}", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    fields = %i[title ingredients instructions timers tags servings prep_time cook_time notes]
    changed = fields.select { |key| payload[key].present? }
    sub = changed.map { |key| key.to_s.tr("_", " ") }.join(", ").presence
    verb = payload[:action].to_sym == :add ? "Save" : "Change"
    { title: "#{verb} #{payload[:title_now]}", sub: sub }
  },
  execute:     ->(payload, ctx) {
    recipe = Recipe.find_by(id: payload[:recipe_id])
    recipe ||= Recipe.new(user: ctx.user, title: payload[:title_now])
    recipe.title = payload[:title].to_s.squish if payload[:title].present?
    %i[ingredients instructions timers servings prep_time cook_time notes].each { |key|
      recipe[key] = payload[key].to_s.strip if payload[key].present?
    }
    recipe.tag_list = payload[:tags] if payload[:tags].present?
    recipe.save!
    { title: recipe.title, url: Rails.application.routes.url_helpers.recipe_path(recipe) }
  },
  receipt:     ->(result, _ctx) { "📖 [#{result[:title]}](#{result[:url]})" },
)
