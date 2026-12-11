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
  def matching(text)
    wanted = words_of(text)
    return {} if wanted.empty?

    menu = items("")
    said = text.to_s.squish.downcase
    exact = menu.find { |item|
      [item[:name], item[:alias]].any? { |name| name.squish.downcase == said }
    }
    return exact if exact

    held = menu.select { |item| (wanted - words_of("#{item[:name]} #{item[:alias]}")).empty? }
    held.one? ? held.first : {}
  end

  private

  # A count like "x4" says how many, not what.
  def words_of(text)
    text.to_s.downcase.scan(/[[:alnum:]]+/).grep_v(/\Ax?\d+x?\z/).map(&:singularize).uniq
  end
end
