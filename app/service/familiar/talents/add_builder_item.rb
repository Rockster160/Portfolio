Familiar::Talents.register(
  name:        :add_builder_item,
  summary:     "Put a new item on a Stock page (pantry, fridge - with its stock) or a Meals page " \
               "(with its calories). Once called List and Meal Builders.",
  description: <<~TXT,
    Put something new on one of their Stock or Meals pages, so it's there to
    pick from next time. Stock pages were called List Builders, and Meals pages
    Meal Builders; either name means the same pages.

    A Stock page (a Pantry, a Fridge, Drinks) is the household's stocked
    supplies: food, drinks, cleaning and bathroom things, softener salt, the
    stuff that gets used up and bought again. Each item keeps `stock`, how
    many are on hand, and `low`, the count that means it's time to buy more.
    "Add softener salt to the pantry with 0 stock" is this call with
    builder "Pantry", item "Softener Salt", stock 0.

    A Meals page is what they eat and drink, for logging: each item has
    `calories` for one serving and a `category` ("Food", "Drink", "Snack").

    `builder` is the page's name, from `lists.builders`; when they name only
    the kind ("add it to my stock", "put it on the meal builder"), pass that
    and their one page of it is used. `item` is the thing, named the way it
    should show on the page - "Softener Salt", not "some softener salt". Pass only the fields they gave; stock starts at 0
    when they didn't say. An item already on the page is changed with
    `edit_builder_item` instead.
  TXT
  feature:     :lists,
  args:        {
    builder:     { type: :string,  required: true,  description: "Page name, from lists.builders" },
    item:        { type: :string,  required: true,  description: "The item, named the way it should show" },
    kind:        { type: :string,  required: false, description: "\"stock\" or \"meals\", when two pages share a name" },
    stock:       { type: :integer, required: false, description: "Stock: how many are on hand" },
    low:         { type: :integer, required: false, description: "Stock: the count that means buy more" },
    calories:    { type: :integer, required: false, description: "Meals: calories in one serving" },
    category:    { type: :string,  required: false, description: "Meals: Food, Drink, Snack..." },
    alias:       { type: :string,  required: false, description: "Meals: another name it's logged by" },
    description: { type: :string,  required: false, description: "Meals: anything longer worth keeping" },
  },
  confirm:     ->(payload, ctx) {
    builder = Familiar::Builders.resolve(ctx.user, payload[:builder], kind: payload[:kind])
    name = payload[:item].to_s.squish
    raise "nothing to add" if name.blank?
    if Familiar::Builders.index_of(builder, name)
      raise "#{name} is already on #{builder.name} - edit_builder_item changes it"
    end

    list_only = %i[stock low].reject { |key| payload[key].nil? }
    meal_only = %i[calories category alias description].select { |key| payload[key].present? }
    if builder.is_a?(ListBuilder) && meal_only.any?
      raise "#{builder.name} is a Stock page, which has no #{meal_only.to_sentence}"
    end
    if builder.is_a?(MealBuilder) && list_only.any?
      raise "#{builder.name} is a Meals page, which has no #{list_only.to_sentence}"
    end

    resolved = { builder_model: builder.class.name, builder_id: builder.id, builder_name: builder.name, item: name }
    { summary: "Add #{name} to #{builder.name}?", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    details = [
      ("#{payload[:stock].to_i} on hand" unless payload[:stock].nil?),
      ("low at #{payload[:low]}" unless payload[:low].nil?),
      ("#{payload[:calories]} cal" unless payload[:calories].nil?),
      payload[:category].presence,
    ].compact
    sub = ["🧺 #{payload[:builder_name]}", details.join(" · ").presence].compact.join("\n")
    { title: payload[:item].to_s, sub: sub }
  },
  merge_key:   ->(payload) { "add_builder_item:#{payload[:builder_model]}:#{payload[:builder_id]}:#{payload[:item].to_s.downcase}" },
  supersedes:  true,
  # Level 2: it goes on immediately as a pre-checked row and unticks straight back off.
  level:       2,
  execute:     ->(payload, _ctx) {
    builder = Familiar::Builders.find(payload[:builder_model], payload[:builder_id])
    item = (
      if builder.is_a?(ListBuilder)
        { name: payload[:item], img: "", stock: payload[:stock].to_i, low: payload[:low]&.to_i }
      else
        {
          category:    payload[:category].to_s.squish.capitalize.presence || "Food",
          name:        payload[:item],
          cal:         payload[:calories].to_i,
          img:         builder.emoji_for(payload[:item]),
          tag:         "",
          alias:       payload[:alias].to_s.squish.presence,
          description: payload[:description].to_s.squish.presence,
        }
      end
    ).compact

    at = Familiar::Builders.change!(builder) { |items|
      raise "#{payload[:item]} is already on #{builder.name}" if items.any? { |i| i[:name].to_s.casecmp?(item[:name]) }

      items << item
      items.length - 1
    }

    {
      builder: builder.name,
      item:    item[:name],
      stock:   item[:stock],
      revert:  {
        op:      "updated",
        model:   builder.class.name,
        id:      builder.id,
        before:  Familiar::Builders.before(now: item[:name], was: nil, at: at),
        summary: "took #{item[:name]} off #{builder.name}",
      },
    }.compact
  },
  receipt:     ->(result, _ctx) {
    stock = result[:stock].nil? ? "" : " (#{result[:stock]} on hand)"
    "Added #{result[:item]} to #{result[:builder]}#{stock} ✓"
  },
)
