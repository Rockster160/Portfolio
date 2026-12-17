# What the kitchen tablet shows: its quick timers, the recipes marked for the
# kitchen, whose Familiar a timer can go to, and the page's own settings.
#
# The quick timers and the settings live on the person's "kitchen" timer page,
# so the quick buttons are edited where every other page's are
# (/timers/page/kitchen), and the settings sit in its `meta`.
class KitchenBoard
  PAGE_SLUG = "kitchen".freeze
  # Recipes carrying this tag are the ones the kitchen offers. The rest of a
  # recipe's tags are what it's browsed by.
  RECIPE_TAG = "kitchen".freeze
  SOFT_OFF_MINUTES = 30
  # Choices the settings sheet offers, so it needs no keyboard. 0 is never.
  SOFT_OFF_CHOICES = [0, 5, 10, 15, 30, 45, 60, 120].freeze
  # The entity kinds offered as kitchen lights.
  LIGHT_DOMAINS = ["light", "switch", "fan"].freeze
  LIGHT_RX = /\A(#{LIGHT_DOMAINS.join("|")})\.[a-z0-9_]+\z/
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
      ingredients: recipe.ingredients_list,
      steps:       recipe.steps_list,
      notes:       recipe.notes.to_s.strip.presence,
    }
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
      quick_timers: quick_timers,
      recipes:      recipes,
      sent:         KitchenSend.pending(page),
      settings:     settings,
      edit_url:     Rails.application.routes.url_helpers.timer_page_path(page.slug),
    }
  end

  def settings
    meta = page.meta.to_h
    minutes = meta.key?("soft_off_minutes") ? meta["soft_off_minutes"].to_i : SOFT_OFF_MINUTES
    {
      soft_off_minutes: minutes,
      soft_off_choices: SOFT_OFF_CHOICES,
      lights:           Array(meta["lights"]).map(&:to_s).compact_blank,
    }
  end

  # Takes only what the sheet edits: a soft-off choice from the list, and light
  # entity ids that look like one.
  def update_settings!(soft_off_minutes: nil, lights: nil)
    patch = {}
    if !soft_off_minutes.nil? && SOFT_OFF_CHOICES.include?(soft_off_minutes.to_i)
      patch[:soft_off_minutes] = soft_off_minutes.to_i
    end
    unless lights.nil?
      entities = Array(lights).map { |entity| entity.to_s.strip.downcase }
      patch[:lights] = entities.grep(LIGHT_RX).uniq
    end
    page.merge_meta!(patch)
    settings
  end

  # The household, the signed-in person first. A timer can go to any of them.
  def members
    others = User.where(id: user.chore_household_user_ids).where.not(id: user.id).order(:id)
    [user, *others].map { |member| { id: member.id, name: member.first_name } }
  end

  def quick_timers
    buttons = page.quick_buttons.ordered.select { |button| button.duration_seconds.to_i.positive? }
    buttons.map { |button|
      name, temperature = Recipe.split_temperature(button.label)
      {
        id:          button.id,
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
    scope.to_a.uniq(&:id).sort_by { |recipe| recipe.title.to_s.downcase }.map { |recipe|
      self.class.serialize_recipe(recipe)
    }
  end

  # The light-like entities Home Assistant has, for the settings sheet to offer.
  # Read through the server's own connection, since the sheet is set up rarely
  # and the tablet's app only knows the entities it's already watching. Empty
  # when Home Assistant can't be reached.
  def hass_entities
    base, headers = hass_connection
    return [] if base.nil?

    res = ::RestClient::Request.execute(
      method:       :get,
      url:          "#{base}/api/states",
      headers:      headers,
      open_timeout: HASS_TIMEOUT,
      timeout:      HASS_TIMEOUT,
    )
    ::JSON.parse(res.body).filter_map { |state|
      entity = state["entity_id"].to_s
      next unless LIGHT_DOMAINS.include?(entity.split(".").first)

      { entity_id: entity, name: state.dig("attributes", "friendly_name").presence || entity }
    }.sort_by { |entity| entity[:name].downcase }
  rescue StandardError => e
    Rails.logger.info("[KitchenBoard] couldn't list Home Assistant entities: #{e.class}: #{e.message}")
    []
  end

  private

  def create_page!
    created = user.timer_pages.create!(
      name: "Kitchen",
      slug: PAGE_SLUG,
      meta: { quicks_seeded: true, soft_off_minutes: SOFT_OFF_MINUTES, lights: [] },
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
