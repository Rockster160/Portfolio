module Menu
  # Whether the household has what a dish needs, by the Stock pages (Pantry,
  # Fridge…). An ingredient matched to a stock item is on hand when its stock is
  # above zero. One that isn't stocked anywhere goes by its mark (MenuIngredient)
  # when it has one, and is otherwise assumed on hand unless it's something
  # fresh, which nobody keeps for long.
  class Ingredients
    # The front of an ingredient line that's an amount: "1 1/2", "½", "2-3".
    AMOUNT_RX = %r{\A[\d\s/½⅓⅔¼¾⅛.,\-–]+}
    UNITS = <<~WORDS.split.freeze
      c cup cups tbsp tbs tablespoon tablespoons tsp teaspoon teaspoons oz ounce ounces lb lbs
      pound pounds g gram grams kg ml l liter liters qt quart quarts pt pint pints can cans jar
      jars pkg package packages bag bags box boxes clove cloves slice slices pinch dash stick
      sticks bunch bunches head heads handful sprig sprigs piece pieces of large small medium
    WORDS
    UNIT_RX = /\A(?:#{UNITS.join("|")})\b\.?\s*/i
    # Words that make a line a fresh ingredient: produce, meat and fish, dairy,
    # bread. Matched as whole words in the ingredient's name.
    FRESH = <<~WORDS.split.to_set.freeze
      lettuce spinach kale arugula cabbage tomato tomatoes cucumber cucumbers zucchini squash
      broccoli cauliflower carrot carrots celery asparagus mushroom mushrooms avocado avocados
      lemon lemons lime limes apple apples banana bananas berries strawberries blueberries
      raspberries grapes peach peaches pear pears cilantro parsley basil mint dill scallion
      scallions jalapeno jalapenos potato potatoes onion onions chicken beef steak pork bacon
      sausage turkey ham salmon tuna shrimp fish cod tilapia milk cream yogurt bread buns
      tortillas
    WORDS
    # A fresh word with one of these is something kept, so not fresh: "frozen
    # broccoli", "chicken broth", "tomato paste", "coconut milk".
    KEPT_RX = /
      \b(frozen|canned|dried|dry|powder|powdered|jarred|shelf|instant|minced\ garlic|broth|stock
      |bouillon|sauce|paste|seasoning|coconut|condensed|evaporated)\b
    /xi

    def initialize(user)
      @user = user
    end

    # The name in an ingredient line: "1/2c Grated Cheese, divided" is
    # "Grated Cheese".
    def self.name_of(line)
      text = line.to_s.sub(Recipe::BULLET_RX, "").gsub(/\([^)]*\)/, " ").squish
      text = text.sub(AMOUNT_RX, "")
      2.times { text = text.sub(/\A\d*\s*/, "").sub(UNIT_RX, "") }
      text.split(/,|\bfor\b|\bto taste\b/i).first.to_s.squish.sub(/\A(?:of)\s+/i, "")
    end

    def self.words(text)
      text.to_s.downcase.scan(/[a-z]+/).to_set(&:singularize)
    end

    def self.fresh?(name)
      return false if name.to_s.match?(KEPT_RX)

      name.to_s.downcase.scan(/[a-z]+/).any? { |word|
        FRESH.include?(word) || FRESH.include?(word.singularize)
      }
    end

    # Each stock item in the household, with the page (and so list) it's on.
    def stock
      @stock ||= (
        builders = ListBuilder.where(user_id: @user.chore_household_user_ids).includes(:list)
        items = builders.flat_map { |builder|
          builder.items.map { |item|
            {
              name:    item[:name].to_s,
              words:   self.class.words(item[:name]),
              stock:   item[:stock].to_i,
              builder: builder,
            }
          }
        }
        items.reject { |item| item[:words].empty? }
      )
    end

    # The stock item an ingredient is: every word of one in the other, the
    # closest in size winning.
    def stock_item(name)
      words = self.class.words(name)
      return if words.empty?

      found = stock.select { |item| item[:words].subset?(words) || words.subset?(item[:words]) }
      found.min_by { |item| (item[:words].size - words.size).abs }
    end

    def on_hand?(name)
      status(name)[:on_hand]
    end

    # Whether it's on hand and why: :stock (its stock page says), :always or
    # :never (its mark), :fresh or :kept (neither, so by the kind of thing).
    def status(name)
      item = stock_item(name)
      return { on_hand: item[:stock].positive?, by: :stock, stock: item[:stock] } if item

      mark = mark_for(name)
      return { on_hand: mark.assume_sym == :always, by: mark.assume_sym, mark: mark.name } if mark

      fresh = self.class.fresh?(name)
      { on_hand: !fresh, by: fresh ? :fresh : :kept }
    end

    def marks
      @marks ||= MenuIngredient.where(user: Menu.owner(@user)).order(:name).to_a
    end

    # The mark covering an ingredient: one whose words are all in its name, the
    # one with the most words when several are.
    def mark_for(name)
      words = self.class.words(name)
      return if words.empty?

      covering = marks.select { |mark| mark.words.present? && mark.words.subset?(words) }
      covering.max_by { |mark| mark.words.size }
    end

    # What a set of dishes needs that isn't on hand, each name once.
    def missing(dishes)
      Array(dishes).compact.flat_map(&:ingredient_lines).filter_map { |line|
        name = self.class.name_of(line)
        name if name.present? && !on_hand?(name)
      }.uniq(&:downcase)
    end

    # The list a missing ingredient goes on: its stock page's list, else the
    # Pantry's, else a grocery or shopping list.
    def list_for(name)
      stock_item(name)&.dig(:builder)&.list || default_list
    end

    def default_list
      @default_list ||= (
        pantry = ListBuilder.where(user_id: @user.chore_household_user_ids).find { |builder|
          builder.name.match?(/pantry/i)
        }
        pantry&.list || @user.lists.find { |list| list.name.match?(/grocer|shopping/i) }
      )
    end
  end
end
