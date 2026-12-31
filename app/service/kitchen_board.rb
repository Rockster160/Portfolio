# What the kitchen tablet shows: its quick timers, the recipes marked for the
# kitchen, its Home Assistant buttons, whose Familiar a timer can go to, and the
# page's own settings.
#
# The quick timers and the settings live on the person's "kitchen" timer page:
# the quick timers as its quick buttons, the settings, the Home Assistant
# buttons and the order the pad shows them all in as its `meta`.
class KitchenBoard
  PAGE_SLUG = "kitchen".freeze
  # Recipes carrying this tag are the ones the kitchen offers. The rest of a
  # recipe's tags are what it's browsed by.
  RECIPE_TAG = "kitchen".freeze
  SOFT_OFF_MINUTES = 30
  # Choices the settings sheet offers, so it needs no keyboard. 0 is never.
  SOFT_OFF_CHOICES = [0, 5, 10, 15, 30, 45, 60, 120].freeze
  # What a button does to each kind of Home Assistant entity it can point at.
  # The toggling kinds show whether they're on; a scene or script just runs.
  BUTTON_SERVICES = {
    light:         [:homeassistant, :toggle],
    switch:        [:homeassistant, :toggle],
    fan:           [:homeassistant, :toggle],
    input_boolean: [:homeassistant, :toggle],
    cover:         [:cover, :toggle],
    scene:         [:scene, :turn_on],
    script:        [:script, :turn_on],
  }.freeze
  ENTITY_RX = /\A(#{BUTTON_SERVICES.keys.join("|")})\.[a-z0-9_]+\z/
  # A light button can hold a level instead, so several buttons on one light
  # each set it to their own brightness rather than toggling it.
  LEVEL_SERVICE = [:light, :turn_on].freeze
  LEVELS = 1..100
  # A search answers this many, best first, so picking an entity never means
  # scrolling through everything Home Assistant has.
  SEARCH_LIMIT = 12
  BUTTON_COLOR = "#F5B83D".freeze
  HASS_TIMEOUT = 5

  # A page made on first visit gets a few named timers to start from.
  STARTERS = [
    { label: "Soft eggs", seconds: 7 * 60 },
    { label: "Pasta", seconds: 10 * 60 },
    { label: "Nuggets 400°", seconds: 12 * 60 },
  ].freeze

  # Everything the tablet draws a recipe from, so one sent to it needs nothing
  # else from the server.
  def self.serialize_recipe(recipe)
    {
      id:          recipe.id,
      title:       recipe.title.to_s,
      tags:        recipe.tags.reject { |tag| tag.casecmp?(RECIPE_TAG) },
      servings:    recipe.servings.presence,
      prep_time:   recipe.prep_time.presence,
      cook_time:   recipe.cook_time.presence,
      timers:      recipe.timer_list.map { |timer|
        { name: timer.name, seconds: timer.seconds, temperature: timer.temperature }
      },
      ingredients: recipe.ingredient_blocks.map { |block| rendered_block(block, recipe) },
      steps:       recipe.instruction_blocks.map { |block| rendered_block(block, recipe) },
      notes:       inline_html(recipe.notes.to_s.strip, recipe),
    }
  end

  # A recipe block with its words rendered the way the recipe page renders
  # them (bold, links, icons, emoji), as HTML the tablet puts in place.
  def self.rendered_block(block, recipe)
    block.to_h { |key, value|
      rendered = (
        case key
        when :rows then value.map { |row| row.map { |cell| inline_html(cell, recipe) } }
        when :tips, :lines then value.map { |line| inline_html(line, recipe) }
        when :heading, :step, :item then inline_html(value, recipe)
        else value
        end
      )
      [key, rendered]
    }
  end

  def self.inline_html(text, recipe)
    return nil if text.blank?

    Markdown.new(text, user: recipe.user).inner_html.to_s
  end

  def self.kitchen_tagged?(tags)
    Array(tags).any? { |tag| tag.to_s.casecmp?(RECIPE_TAG) }
  end

  # Every open kitchen screen of these people fetches its board again, so a
  # change made on a phone shows on the tablet at once.
  def self.changed!(user_ids)
    message = { id: :kitchen, channel: :kitchen, data: { changed: true } }
    User.where(id: user_ids.uniq).find_each { |owner| MonitorChannel.broadcast_to(owner, message) }
  end

  attr_reader :user

  def initialize(user)
    @user = user
  end

  def page
    @page ||= user.timer_pages.find_by(slug: PAGE_SLUG) || create_page!
  end

  def as_json(*)
    {
      saved_at:     Time.current.iso8601(3),
      version:      ShellVersion.current,
      me:           user.id,
      members:      members,
      household:    household,
      **pad,
      recipes:      recipes,
      sent:         KitchenSend.pending(page),
      settings:     settings,
      menu:         Menu::Board.new(user).kitchen,
      timers:       timers,
    }
  end

  # Timers the household's Familiars started for the kitchen ("start a pasta
  # timer on the kitchen"), still counting, paused, or ringing unanswered. The
  # tablet takes each one it doesn't have yet as its owner's.
  def timers
    scope = Timer.live.where(user_id: user.chore_household_user_ids, kind: :countdown)
    scope = scope.where("timers.metadata->>'kitchen' = 'true'").where(confirmed_at: nil)
    scope.where("started_at IS NOT NULL OR paused_at IS NOT NULL").order(:id).map { |timer|
      name, temperature = Recipe.split_temperature(timer.name)
      {
        id:                  timer.id,
        owner:               timer.user_id,
        name:                name.presence || timer.name,
        temperature:         temperature || timer.metadata.to_h["temperature"],
        duration_ms:         timer.duration_ms,
        started_at:          timer.started_at&.iso8601(3),
        end_at:              timer.end_at&.iso8601(3),
        paused_at:           timer.paused_at&.iso8601(3),
        paused_remaining_ms: timer.paused_remaining_ms,
      }
    }
  end

  # The pad's quick timers and buttons, and the one order they're arranged in.
  def pad
    { quick_timers: quick_timers, buttons: buttons, pad_order: pad_order }
  end

  # Keys like "quick:12" and "button:a1b2" in the order they were dragged
  # into; anything added since goes after them.
  def pad_order
    known = quick_timers.map { |quick| "quick:#{quick[:id]}" }
    known += buttons.map { |button| "button:#{button[:id]}" }
    placed = Array(page.meta.to_h["pad_order"]).map(&:to_s) & known
    placed + (known - placed)
  end

  def order_pad!(keys)
    known = pad_order
    placed = Array(keys).map(&:to_s) & known
    page.merge_meta!(pad_order: placed + (known - placed))
  end

  # A quick timer on the kitchen's page: a name, which may carry a
  # temperature for the circle ("Pizza 425°"), and a length.
  def save_quick_timer!(name:, seconds:, id: nil)
    seconds = seconds.to_i
    raise ArgumentError, "Give the timer a length." unless seconds.positive?

    quick = id ? page.quick_buttons.find(id) : page.quick_buttons.new(user: user, pinned: true)
    quick.sort_order = page.quick_buttons.maximum(:sort_order).to_i + 1 if quick.new_record?
    quick.update!(
      label:            name.to_s.strip.first(40).presence,
      duration_seconds: seconds,
      template:         { kind: :countdown, duration_ms: seconds * 1000 },
    )
  end

  def remove_quick_timer!(id)
    page.quick_buttons.find(id).destroy!
  end

  def settings
    meta = page.meta.to_h
    minutes = meta.key?("soft_off_minutes") ? meta["soft_off_minutes"].to_i : SOFT_OFF_MINUTES
    {
      soft_off_minutes: minutes,
      soft_off_choices: SOFT_OFF_CHOICES,
      member_ids:       member_ids,
    }
  end

  # Takes only what the page edits: a soft-off choice from the list, who
  # timers can go to, from the household, and the order of the recipe tabs.
  def update_settings!(soft_off_minutes: nil, member_ids: nil, recipe_order: nil)
    patch = {}
    if !soft_off_minutes.nil? && SOFT_OFF_CHOICES.include?(soft_off_minutes.to_i)
      patch[:soft_off_minutes] = soft_off_minutes.to_i
    end
    unless member_ids.nil?
      allowed = household.pluck(:id)
      patch[:member_ids] = Array(member_ids).map(&:to_i).select { |id| allowed.include?(id) }.uniq
    end
    unless recipe_order.nil?
      patch[:recipe_order] = Array(recipe_order).map(&:to_i).select(&:positive?).uniq
    end
    page.merge_meta!(patch)
    settings
  end

  # The household, the signed-in person first.
  def household
    @household ||= (
      others = User.where(id: user.chore_household_user_ids).where.not(id: user.id).order(:id)
      [user, *others].map { |member| { id: member.id, name: member.first_name } }
    )
  end

  # Who a timer started here can go to: the household, or the ones the
  # settings chose from it.
  def members
    chosen = page.meta.to_h["member_ids"]
    return household if chosen.nil?

    household.select { |member| chosen.include?(member[:id]) }
  end

  def member_ids
    members.pluck(:id)
  end

  # The kitchen's own buttons, each pointed at a Home Assistant entity.
  # Kitchens set up while these were a list of lights get one button each.
  def buttons
    stored = page.meta.to_h["buttons"]
    stored = Array(page.meta.to_h["lights"]).map { |entity| { "entity_id" => entity } } if stored.nil?
    stored.filter_map { |button| serialize_button(button) }
  end

  def save_button!(attrs, id: nil)
    entity = attrs[:entity_id].to_s.strip.downcase
    raise ArgumentError, "Pick something in Home Assistant for this button." unless entity.match?(ENTITY_RX)

    list = stored_buttons
    current = id && list.find { |button| button["id"] == id }
    raise ActiveRecord::RecordNotFound if id && current.nil?

    saved = {
      "id"        => current&.dig("id") || SecureRandom.hex(4),
      "name"      => attrs[:name].to_s.strip.first(40).presence,
      "icon"      => attrs[:icon].to_s.strip.presence,
      "color"     => attrs[:color].to_s.match?(/\A#\h{6}\z/) ? attrs[:color].to_s : nil,
      "entity_id" => entity,
      "level"     => level_for(entity, attrs[:level]),
    }.compact
    list = current ? list.map { |button| button["id"] == id ? saved : button } : list + [saved]
    page.merge_meta!(buttons: list)
    serialize_button(saved)
  end

  def remove_button!(id)
    page.merge_meta!(buttons: stored_buttons.reject { |button| button["id"] == id })
  end

  # Runs a button through the server's own Home Assistant connection, for a
  # screen whose app can't reach Home Assistant itself (or a plain browser).
  def press_button!(id)
    button = buttons.find { |candidate| candidate[:id] == id }
    raise ActiveRecord::RecordNotFound if button.nil?

    base, headers = hass_connection
    raise ArgumentError, "Home Assistant isn't set up for this household." if base.nil?

    domain, service = button[:service]
    ::RestClient::Request.execute(
      method:       :post,
      url:          "#{base}/api/services/#{domain}/#{service}",
      payload:      { entity_id: button[:entity_id], **button[:data] }.to_json,
      headers:      headers,
      open_timeout: HASS_TIMEOUT,
      timeout:      HASS_TIMEOUT,
    )
    button
  end

  def quick_timers
    buttons = page.quick_buttons.ordered.select { |button| button.duration_seconds.to_i.positive? }
    buttons.map { |button|
      name, temperature = Recipe.split_temperature(button.label)
      {
        id:          button.id,
        label:       button.label,
        name:        name.presence || Recipe.short_duration(button.duration_seconds),
        temperature: temperature,
        seconds:     button.duration_seconds,
        color:       button.color,
      }
    }
  end

  def recipes
    scope = Recipe.viewable(user).where(
      "EXISTS (SELECT 1 FROM unnest(recipes.tags) AS tag WHERE LOWER(tag) = ?)",
      RECIPE_TAG,
    )
    order = Array(page.meta.to_h["recipe_order"])
    # In the order they were dragged into, and any recipe tagged since after
    # them by title.
    sorted = scope.to_a.uniq(&:id).sort_by { |recipe|
      [order.index(recipe.id) || order.length, recipe.title.to_s.downcase]
    }
    sorted.map { |recipe| self.class.serialize_recipe(recipe) }
  end

  # The household's recipes the kitchen doesn't show yet, by title, each
  # saying whose it is when it isn't the signed-in person's.
  def recipe_choices
    names = household.to_h { |member| [member[:id], member[:name]] }
    choices = household_recipes.to_a.uniq(&:id).reject { |recipe|
      self.class.kitchen_tagged?(recipe.tags)
    }
    choices.sort_by { |recipe| recipe.title.to_s.downcase }.map { |recipe|
      {
        id:    recipe.id,
        title: recipe.title.to_s,
        from:  recipe.user_id == user.id ? nil : names[recipe.user_id],
      }
    }
  end

  # Puts one of the household's recipes on the kitchen or takes it off, by its
  # "kitchen" tag, so the recipe page and every kitchen in the household agree.
  def show_recipe!(id, shown)
    recipe = household_recipes.find_by(id: id)
    raise ArgumentError, "Only the household's own recipes can go on the kitchen." if recipe.nil?

    others = recipe.tags.reject { |tag| tag.casecmp?(RECIPE_TAG) }
    recipe.update!(tags: shown ? others + [RECIPE_TAG] : others)
  end

  # The entities a button can point at whose name or id holds every word of
  # `query`, best first: names starting with it, then the rest by name. Read
  # through the server's own connection, since buttons are set up rarely and
  # the tablet's app only knows the entities it's already watching. Nothing for
  # a blank query, and nothing when Home Assistant can't be reached.
  def hass_entities(query)
    words = query.to_s.downcase.split
    return [] if words.empty?

    base, headers = hass_connection
    return [] if base.nil?

    res = ::RestClient::Request.execute(
      method:       :get,
      url:          "#{base}/api/states",
      headers:      headers,
      open_timeout: HASS_TIMEOUT,
      timeout:      HASS_TIMEOUT,
    )
    found = ::JSON.parse(res.body).filter_map { |state|
      entity = state["entity_id"].to_s
      next unless entity.match?(ENTITY_RX)

      name = state.dig("attributes", "friendly_name").presence || entity
      haystack = "#{name} #{entity}".downcase
      next unless words.all? { |word| haystack.include?(word) }

      { entity_id: entity, name: name, state: state["state"] }
    }
    found.sort_by { |entity|
      [entity[:name].downcase.start_with?(words.first) ? 0 : 1, entity[:name].downcase]
    }.first(SEARCH_LIMIT)
  rescue StandardError => e
    Rails.logger.info("[KitchenBoard] couldn't list Home Assistant entities: #{e.class}: #{e.message}")
    []
  end

  private

  def household_recipes
    Recipe.viewable(user).where(user_id: user.chore_household_user_ids)
  end

  def stored_buttons
    stored = page.meta.to_h["buttons"]
    return stored.map(&:dup) unless stored.nil?

    buttons.map { |button| { "id" => button[:id], "entity_id" => button[:entity_id] } }
  end

  # What the tablet draws a button from. One kept from the old list of lights
  # has no id of its own yet, so it takes one from its entity until it's saved.
  def serialize_button(button)
    entity = button["entity_id"].to_s
    return unless entity.match?(ENTITY_RX)

    domain = entity.split(".").first.to_sym
    level = level_for(entity, button["level"])
    service = level ? LEVEL_SERVICE : BUTTON_SERVICES.fetch(domain)
    name = button["name"].presence || entity.split(".").last.tr("_", " ").titleize
    {
      id:         button["id"].presence || entity,
      name:       name,
      short_name: name,
      entity_id:  entity,
      service:    service,
      data:       level ? { brightness_pct: level } : {},
      level:      level,
      toggles:    service.last == :toggle,
      color:      button["color"].presence || BUTTON_COLOR,
      icon_ref:   button["icon"].presence,
      **Familiar::HearthIcon.fields(button["icon"]),
    }
  end

  # A whole percentage for a light, and nothing for anything else or for a
  # blank or out-of-range one, which leaves the button toggling.
  def level_for(entity, level)
    return unless entity.start_with?("light.")

    value = Integer(level.to_s.strip, exception: false)
    value if LEVELS.cover?(value)
  end

  def create_page!
    created = user.timer_pages.create!(
      name: "Kitchen",
      slug: PAGE_SLUG,
      meta: { quicks_seeded: true, soft_off_minutes: SOFT_OFF_MINUTES, buttons: [] },
    )
    STARTERS.each_with_index { |starter, index|
      created.quick_buttons.create!(
        user:             user,
        label:            starter[:label],
        duration_seconds: starter[:seconds],
        sort_order:       index,
        pinned:           true,
        template:         { kind: :countdown, duration_ms: starter[:seconds] * 1000 },
      )
    }
    created
  end

  # The household member whose Home Assistant connection is set up, the
  # signed-in person's own first.
  def hass_connection
    [user.id, *user.chore_household_user_ids].uniq.each { |id|
      connection = ::Dispel::Devices::Hass.connection(User.find_by(id: id))
      return connection if connection
    }
    nil
  end
end
