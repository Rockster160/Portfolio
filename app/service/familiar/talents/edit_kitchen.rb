Familiar::Talents.register(
  name:        :edit_kitchen,
  summary:     "Change the kitchen tablet: put a recipe on its tabs or take one off, " \
               "add/change/remove a quick timer button, add or remove a Home Assistant button.",
  description: <<~TXT,
    Changes what the household's kitchen tablet keeps on it.

    - add_recipe / remove_recipe: a recipe on the kitchen's tabs, by name
      (`recipe`). For opening one on the tablet right now, send_recipe_to_kitchen.
    - add_quick_timer: a button that starts a timer of that length with one
      tap. `name` may carry a temperature ("Pizza 425°"), `minutes` or
      `seconds` its length. change_quick_timer finds it by `name` and takes
      `new_name` and/or a new length. remove_quick_timer takes it off.
      Starting a countdown on the kitchen now is set_timer with `kitchen`.
    - add_button: a button that runs something in Home Assistant. `entity`
      is what it runs, as they said it ("under cabinet lights"); `name` what
      the button says. remove_button takes one off by `name`.
  TXT
  args:        {
    action:   {
      type:        :enum,
      required:    true,
      values:      %i[
        add_recipe
        remove_recipe
        add_quick_timer
        change_quick_timer
        remove_quick_timer
        add_button
        remove_button
      ],
      description: "What to change",
    },
    recipe:   { type: :string, required: false, description: "The recipe, for add_recipe / remove_recipe" },
    name:     { type: :string, required: false, description: "The quick timer or button" },
    new_name: { type: :string, required: false, description: "change_quick_timer: its new name" },
    minutes:  { type: :integer, required: false, description: "A quick timer's length in minutes" },
    seconds:  { type: :integer, required: false, description: "A quick timer's length in seconds, when not whole minutes" },
    entity:   { type: :string, required: false, description: "add_button: what it runs in Home Assistant, as they said it" },
  },
  auto:        true,
  confirm:     ->(payload, ctx) {
    board = Familiar::KitchenTalk.board(ctx.user)
    action = payload[:action].to_sym
    length = payload[:seconds].to_i + (payload[:minutes].to_i * 60)
    resolved = { action: action, seconds: length.positive? ? length : nil }
    case action
    when :add_recipe, :remove_recipe
      recipe = KitchenSend.find_recipe(ctx.user, payload[:recipe])
      resolved.merge!(recipe_id: recipe.id, label_now: recipe.title)
    when :add_quick_timer
      raise ArgumentError, "a quick timer needs a length" unless length.positive?

      resolved[:label_now] = payload[:name].to_s.squish.presence || Recipe.short_duration(length)
    when :change_quick_timer, :remove_quick_timer
      quick = Familiar::KitchenTalk.quick_timer(board, payload[:name])
      resolved.merge!(quick_id: quick[:id], label_now: quick[:label])
    when :add_button
      found = board.hass_entities(payload[:entity]).first
      quoted = payload[:entity].to_s.squish.inspect
      raise ArgumentError, "nothing in Home Assistant matches #{quoted}" if found.nil?

      name = payload[:name].to_s.squish.presence || found[:name]
      resolved.merge!(entity_id: found[:entity_id], label_now: name)
    when :remove_button
      button = Familiar::KitchenTalk.button(board, payload[:name])
      resolved.merge!(button_id: button[:id], label_now: button[:name])
    end
    { summary: "Kitchen: #{action.to_s.tr("_", " ")}", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    "#{payload[:action].to_s.tr("_", " ").capitalize}: #{payload[:label_now]}"
  },
  execute:     ->(payload, ctx) {
    board = Familiar::KitchenTalk.board(ctx.user)
    case payload[:action].to_sym
    when :add_recipe then board.show_recipe!(payload[:recipe_id], true)
    when :remove_recipe then board.show_recipe!(payload[:recipe_id], false)
    when :add_quick_timer
      board.save_quick_timer!(name: payload[:label_now], seconds: payload[:seconds])
    when :change_quick_timer
      quick = board.quick_timers.find { |each_quick| each_quick[:id] == payload[:quick_id].to_i }
      raise ArgumentError, "that quick timer is gone" if quick.nil?

      board.save_quick_timer!(
        id:      quick[:id],
        name:    payload[:new_name].to_s.squish.presence || quick[:label],
        seconds: payload[:seconds] || quick[:seconds],
      )
    when :remove_quick_timer then board.remove_quick_timer!(payload[:quick_id])
    when :add_button
      board.save_button!({ name: payload[:label_now], entity_id: payload[:entity_id] })
    when :remove_button then board.remove_button!(payload[:button_id].to_s)
    end
    KitchenBoard.changed!(ctx.user.chore_household_user_ids)
    { done: payload[:action], what: payload[:label_now] }
  },
  receipt:     ->(result, _ctx) {
    "🍳 #{result[:done].to_s.tr("_", " ").capitalize}: #{result[:what]}"
  },
)
