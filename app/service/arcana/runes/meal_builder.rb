# Arcana's way onto the Meal Builder pages, so a food logged once can be picked
# from the builder after.
class Arcana::Runes::MealBuilder < Arcana::Runes::Base
  def transmute(value)
    value
  end

  # MealBuilder.add("Food", "Boiled egg", 100) -> true once it's on a builder,
  # false when there's no builder or no name.
  def add(category, name, calories)
    builder = ::MealBuilder.where(user: @casting.user).for_category(category)
    return false if builder.nil?

    builder.add_item!(category: category, name: name, cal: calories)
  end

  # MealBuilder.serving("Cashews", 0.25) -> "Cashews ¼"; "Salami x8" for 8.
  def serving(name, count) # rubocop:disable Rails/Delegate
    ::MealBuilder.serving(name, count)
  end

  # MealBuilder.meal("snack plate") -> the saved meal named that, with name,
  # category, cal (the total) and items, each part's name to its calories.
  # {} when no meal is named that.
  def meal(name)
    found = ::MealBuilder.where(user: @casting.user).meal_named(name)
    return {} if found.nil?

    {
      name:     found[:name].to_s,
      category: found[:category].to_s,
      cal:      found[:cal].to_i,
      items:    Array(found[:parts]).to_h { |part| [part[:name].to_s, part[:cal].to_i] },
    }
  end

  # MealBuilder.saveMeal("Food", "Snack Plate", rows) -> true once a meal of
  # those rows (each a name or label, and cal or calories) is on the builder
  # for its category. Saving under a meal's name again replaces it.
  def saveMeal(category, name, rows) # rubocop:disable Naming/MethodName
    builder = ::MealBuilder.where(user: @casting.user).for_category(category)
    return false if builder.nil?

    builder.save_meal!(category: category, name: name, parts: rows)
  end

  # MealBuilder.items("Food") -> that builder's items, or every builder's when
  # the name is blank. The first builder to list a name wins, so a copy kept on
  # a trip builder doesn't show up twice.
  def items(builder_name)
    builders = ::MealBuilder.where(user: @casting.user).order(:id)
    builders = builders.where("LOWER(name) = ?", builder_name.to_s.downcase) if builder_name.present?

    builders.flat_map(&:items).uniq { |item| item[:name].to_s.downcase }.map { |item|
      {
        name:     item[:name].to_s,
        alias:    item[:alias].to_s,
        category: item[:category].to_s,
        cal:      item[:cal].to_i,
      }
    }
  end

  # MealBuilder.matching("Black Pepper Sausage") -> the one item, shaped like
  # `items`, whose name or alias holds every word of it, in any order and
  # either number. An item named exactly that wins outright. {} when nothing
  # holds them all, or several do and there is no telling which was meant.
  #
  # MealBuilder.matching("Pilaf", "Sausage x3 Pilaf ⅔") -> where several hold
  # the words, the whole of what they typed can still tell them apart: the
  # one item whose own words beyond the ones they share (a size like ⅔) were
  # all typed.
  def matching(text, typed="")
    wanted = words_of(text)
    return {} if wanted.empty?

    menu = items("")
    said = text.to_s.squish.downcase
    exact = menu.find { |item|
      [item[:name], item[:alias]].any? { |name| name.squish.downcase == said }
    }
    return exact if exact

    held = menu.select { |item| (wanted - words_of(item_text(item))).empty? }
    return held.first if held.one?

    told_apart(held, typed)
  end

  private

  # A count like "x4" says how many, not what.
  def words_of(text)
    text.to_s.downcase.scan(/[[:alnum:]]+/).grep_v(/\Ax?\d+x?\z/).map(&:singularize).uniq
  end

  # A size like ⅔ isn't a word, but between Rice Pilaf ⅓ and Rice Pilaf ⅔ it
  # is the only thing that differs.
  def sized_words_of(text)
    words_of(text) | text.to_s.scan(/[\u00BC-\u00BE\u2150-\u215E]/)
  end

  def item_text(item) = "#{item[:name]} #{item[:alias]}"

  def told_apart(held, typed)
    return {} unless held.many? && typed.present?

    typed_words = sized_words_of(typed)
    own = held.to_h { |item| [item, sized_words_of(item_text(item))] }
    shared = own.values.reduce(:&)
    told = held.select { |item|
      differs = own[item] - shared
      differs.any? && (differs - typed_words).empty?
    }
    told.one? ? told.first : {}
  end
end
