Familiar::Talents.register(
  name:        :edit_builder_item,
  summary:     "Change an item on a Stock or Meals page (once List and Meal Builders): its " \
               "stock, low count, name, calories, category or alias.",
  description: <<~TXT,
    Change an item already on one of their Stock or Meals pages. Stock pages
    were called List Builders, and Meals pages Meal Builders; either name
    means the same pages.

    On a Stock page (a Pantry, a Fridge, Drinks) that is mostly the stock:
    `stock` sets how many are on hand ("we're out of eggs" is stock 0, "there
    are 6 yogurts" is stock 6), and `stock_change` moves it by a number ("I
    used 2 of the frozen salmon" is -2, "bought 3 more cereal" is 3). `low` is
    the count that means it's time to buy more.

    On a Meals page it's `calories` for one serving, `category`, `alias`
    (another name it gets logged by) and `description`.

    `rename` gives the item a new name on either kind. `builder` and `item`
    are the names as they are now, and `builder` can be just the kind ("my
    stock") when they have one page of it. The item matches its name in any
    case, or on a Meals page its alias. Pass only what's changing.
  TXT
  feature:     :lists,
  args:        {
    builder:      { type: :string,  required: true,  description: "Page name, from lists.builders" },
    item:         { type: :string,  required: true,  description: "The item as it's named now" },
    kind:         { type: :string,  required: false, description: "\"stock\" or \"meals\", when two pages share a name" },
    rename:       { type: :string,  required: false, description: "Its new name" },
    stock:        { type: :integer, required: false, description: "Stock: set how many are on hand" },
    stock_change: { type: :integer, required: false, description: "Stock: move the stock by this many (-2, 3)" },
    low:          { type: :integer, required: false, description: "Stock: the count that means buy more" },
    calories:     { type: :integer, required: false, description: "Meals: calories in one serving" },
    category:     { type: :string,  required: false, description: "Meals: Food, Drink, Snack..." },
    alias:        { type: :string,  required: false, description: "Meals: another name it's logged by" },
    description:  { type: :string,  required: false, description: "Meals: anything longer worth keeping" },
  },
  confirm:     ->(payload, ctx) {
    builder = Familiar::Builders.resolve(ctx.user, payload[:builder], kind: payload[:kind])
    item = Familiar::Builders.find_item!(builder, payload[:item])

    list_only = %i[stock stock_change low].reject { |key| payload[key].nil? }
    meal_only = %i[calories category alias description].reject { |key| payload[key].nil? }
    if builder.is_a?(ListBuilder) && meal_only.any?
      raise "#{builder.name} is a Stock page, which has no #{meal_only.to_sentence}"
    end
    if builder.is_a?(MealBuilder) && list_only.any?
      raise "#{builder.name} is a Meals page, which has no #{list_only.to_sentence}"
    end
    raise "stock and stock_change both given - pass one" if !payload[:stock].nil? && !payload[:stock_change].nil?
    raise "nothing to change on #{item[:name]}" if (list_only + meal_only).empty? && payload[:rename].blank?

    rename = payload[:rename].to_s.squish.presence
    if rename && !rename.casecmp?(item[:name].to_s) && Familiar::Builders.index_of(builder, rename)
      raise "#{builder.name} already has #{rename}"
    end

    resolved = {
      builder_model: builder.class.name,
      builder_id:    builder.id,
      builder_name:  builder.name,
      item:          item[:name],
      rename:        rename,
    }
    { summary: "Change #{item[:name]} on #{builder.name}?", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    changes = [
      ("→ #{payload[:rename]}" if payload[:rename].present?),
      ("#{payload[:stock]} on hand" unless payload[:stock].nil?),
      (format("%+d on hand", payload[:stock_change].to_i) unless payload[:stock_change].nil?),
      ("low at #{payload[:low]}" unless payload[:low].nil?),
      ("#{payload[:calories]} cal" unless payload[:calories].nil?),
      payload[:category].presence,
      ("aka #{payload[:alias]}" if payload[:alias].present?),
    ].compact
    sub = ["🧺 #{payload[:builder_name]}", changes.join(" · ").presence].compact.join("\n")
    { title: payload[:item].to_s, sub: sub }
  },
  merge_key:   ->(payload) { "edit_builder_item:#{payload[:builder_model]}:#{payload[:builder_id]}:#{payload[:item].to_s.downcase}" },
  supersedes:  true,
  level:       2,
  execute:     ->(payload, _ctx) {
    builder = Familiar::Builders.find(payload[:builder_model], payload[:builder_id])

    was, at, item = Familiar::Builders.change!(builder) { |items|
      at = items.index { |i| i[:name].to_s.casecmp?(payload[:item].to_s) }
      raise "#{payload[:item]} isn't on #{builder.name} any more" if at.nil?

      was = items[at].dup
      item = items[at]
      item[:name] = payload[:rename] if payload[:rename].present?
      item[:stock] = payload[:stock].to_i unless payload[:stock].nil?
      item[:stock] = item[:stock].to_i + payload[:stock_change].to_i unless payload[:stock_change].nil?
      item[:stock] = [item[:stock], 0].max if item.key?(:stock)
      item[:low] = payload[:low].to_i unless payload[:low].nil?
      item[:cal] = payload[:calories].to_i unless payload[:calories].nil?
      item[:category] = payload[:category].to_s.squish.capitalize unless payload[:category].nil?
      item[:alias] = payload[:alias].to_s.squish unless payload[:alias].nil?
      item[:description] = payload[:description].to_s.squish unless payload[:description].nil?
      [was, at, item]
    }

    {
      builder: builder.name,
      item:    item[:name],
      was:     (was[:name] unless was[:name] == item[:name]),
      stock:   (item[:stock] if builder.is_a?(ListBuilder)),
      revert:  {
        op:      "updated",
        model:   builder.class.name,
        id:      builder.id,
        before:  Familiar::Builders.before(now: item[:name], was: was, at: at),
        summary: "put #{was[:name]} back as it was on #{builder.name}",
      },
    }.compact
  },
  receipt:     ->(result, _ctx) {
    renamed = result[:was] ? "#{result[:was]} is now #{result[:item]}" : "Updated #{result[:item]}"
    stock = result[:stock].nil? ? "" : " (#{result[:stock]} on hand)"
    "#{renamed} on #{result[:builder]}#{stock} ✓"
  },
)
