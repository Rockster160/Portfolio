# Arcana's way into a List Builder's stock counts, so something logged elsewhere
# (a drink, a meal) can take one off the shelf.
class Arcana::Runes::ListBuilder < Arcana::Runes::Base
  def transmute(value)
    value
  end

  # ListBuilder.stock("Drinks", "Sprite Zero") -> its stock, or -1 when the
  # builder or the item isn't there.
  def stock(builder_name, item_name)
    item = builder(builder_name)&.item_named(item_name)
    item.nil? ? -1 : item[:stock].to_i
  end

  # ListBuilder.adjust("Drinks", "Sprite Zero", -1) -> the new stock (never
  # below 0), or -1 when the builder or the item isn't there.
  def adjust(builder_name, item_name, by)
    builder(builder_name)&.adjust_stock!(item_name, by.to_i) || -1
  end

  def set_stock(builder_name, item_name, stock)
    builder(builder_name)&.set_stock!(item_name, stock.to_i) || -1
  end

  private

  def builder(name)
    ::ListBuilder.named(@casting.user, name)
  end
end
