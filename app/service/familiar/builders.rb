module Familiar
  # A person's Stock and Meals pages (the ListBuilder and MealBuilder models): pages of things to
  # pick from, each item a row in the page's `items` column. A Stock page's items carry a stock
  # count and feed one list; a Meals page's carry calories and feed what gets logged. The talents
  # reach both through here.
  module Builders
    module_function

    KINDS = {
      list: "Stock",
      meal: "Meals",
    }.freeze

    # Words for a kind rather than one page: the names on the site and the older "builder" names
    # people still use. Said where a page's name goes, they mean that kind's only page.
    KIND_WORDS = {
      list: ["stock", "stock page", "list", "list builder"],
      meal: ["meals", "meals page", "meal", "meal builder", "food builder"],
    }.freeze

    def kind_named(words)
      words = words.to_s.squish.downcase.delete_prefix("my ").delete_prefix("the ")
      words = words.delete_suffix("s") if words.end_with?("builders", "pages")
      KIND_WORDS.find { |_kind, names| names.include?(words) }&.first
    end

    # A Stock page belongs to its list, so anyone the list is shared with has it too.
    def all(user)
      lists = ListBuilder.joins(list: :user_lists).where(user_lists: { user_id: user.id }).distinct.order(:id)
      lists.to_a + MealBuilder.where(user: user).order(:id).to_a
    end

    MODELS = {
      "ListBuilder" => ListBuilder,
      "MealBuilder" => MealBuilder,
    }.freeze

    # A builder a talent resolved earlier, by the model and id it carried.
    def find(model, id)
      MODELS.fetch(model.to_s).find(id)
    end

    def kind(builder)
      builder.is_a?(MealBuilder) ? :meal : :list
    end

    def label(builder)
      KINDS[kind(builder)]
    end

    def summary(user)
      all(user).map { |builder|
        {
          name:  builder.name,
          kind:  label(builder),
          items: builder.items.length,
          list:  (builder.list&.name if kind(builder) == :list),
        }.compact
      }
    end

    # The builder they named: an exact name first, then one whose name starts with what they
    # said on a word, then the kind itself ("my stock", "the meal builder") when they have only
    # one page of it. Two builders sharing a name are told apart by `kind`.
    def resolve(user, name, kind: nil)
      words = name.to_s.squish.downcase
      raise "which page? They have #{names(user)}" if words.empty?

      pool = all(user)
      wanted = kind_named(kind)
      pool = pool.select { |builder| kind(builder) == wanted } if wanted
      exact = pool.select { |builder| builder.name.to_s.squish.downcase == words }
      close = pool.select { |builder| builder.name.to_s.downcase.match?(/(?:\A|\s)#{Regexp.escape(words)}/) }
      generic = kind_named(words)
      by_kind = generic ? pool.select { |builder| kind(builder) == generic } : []
      found = exact.presence || close.presence || by_kind
      return found.first if found.one?

      if found.equal?(by_kind) && found.many?
        raise "they have more than one #{label(found.first)} page: " \
              "#{found.map(&:name).to_sentence} - use its name, or ask which"
      end
      if found.many?
        raise "#{found.map { |b| "#{b.name} (#{label(b)})" }.to_sentence} all match " \
              "#{name.to_s.strip.inspect} - call again with `kind`, or ask which"
      end

      raise "no Stock or Meals page matching #{name.to_s.strip.inspect} - they have #{names(user)}"
    end

    def names(user)
      found = all(user)
      return "no Stock or Meals pages at all" if found.empty?

      found.map { |builder| "#{builder.name} (#{label(builder)})" }.to_sentence
    end

    # Where an item sits: its name in any case, or on a Meals page its alias.
    def index_of(builder, name)
      words = name.to_s.squish.downcase
      return nil if words.empty?

      builder.items.index { |item| item[:name].to_s.squish.downcase == words } ||
        builder.items.index { |item| item[:alias].to_s.squish.downcase == words }
    end

    def find_item!(builder, name)
      at = index_of(builder, name)
      return builder.items[at] if at

      near = builder.items.map { |item| item[:name].to_s }.select { |item|
        item.downcase.include?(name.to_s.squish.downcase)
      }
      hint = near.any? ? " - the closest are #{near.first(5).to_sentence}" : ""
      raise "#{builder.name} has no #{name.to_s.strip.inspect}#{hint}"
    end

    # Reads the builder fresh and writes it back under the same lock the builder's own page
    # takes, so a tap on the page and a change from here can't overwrite each other.
    # The block gets the items to change in place; whatever it returns is returned.
    def change!(builder)
      builder.class.with_advisory_lock("#{kind(builder)}_builder_items_#{builder.id}") {
        builder.reload
        items = builder.items.map(&:dup)
        result = yield items
        builder.update!(items: items)
        builder.broadcast! if builder.respond_to?(:broadcast!)
        result
      }
    end

    # What a dispel needs to put one item back as it was: the name it goes by now (nil once it
    # was removed), the item as it was (nil when it was added), and where it sat.
    def before(now:, was:, at:)
      { builder_item: { now: now, was: was, at: at } }
    end

    def put_back!(builder, before)
      saved = before.to_h.with_indifferent_access.fetch(:builder_item)
      was = saved[:was]&.to_h&.symbolize_keys
      change!(builder) { |items|
        at = saved[:now] && items.index { |item| item[:name].to_s.casecmp?(saved[:now].to_s) }
        if was.nil?
          items.delete_at(at) if at
        elsif at
          items[at] = was
        else
          items.insert(saved[:at].to_i.clamp(0, items.length), was)
        end
      }
    end

    # One item as the model reads it, with only the fields its kind has.
    def row(builder, item)
      if kind(builder) == :list
        {
          name:  item[:name],
          stock: item[:stock].to_i,
          low:   item[:low],
          shows: item[:display],
        }.compact
      else
        {
          name:        item[:name],
          category:    item[:category],
          calories:    item[:cal].to_i,
          alias:       item[:alias].presence,
          tag:         item[:tag].presence,
          description: item[:description].presence,
          parts:       item[:parts].presence&.map { |part| "#{part[:name]} (#{part[:cal]})" },
        }.compact
      end
    end
  end
end
