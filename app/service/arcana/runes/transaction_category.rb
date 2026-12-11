# Arcana bindings for the spending-category vocabulary.
#
# Exists so spells stop carrying their own copy of the list. Spell 453
# ("Transaction Category Rules") and the spell that builds the categorization
# Summons both hardcoded all 22 names; either could drift from Rails and from
# each other, and only the data would show it.
#
#   categories = TransactionCategory.all()::Array
#   Summons.create(... Questions: SummonsQuestion.select("Category", categories))
#
# See ::TransactionCategory for the list itself.
class Arcana::Runes::TransactionCategory < Arcana::Runes::Base
  def transmute(value)
    ::TransactionCategory.cast(value).to_s
  end

  # Alphabetical, matching every other place they are listed. Strings rather
  # than symbols because an Arcana Array holds what a Summons's choices need.
  def all
    ::TransactionCategory::ALL.map(&:to_s)
  end

  # { "eat out" => "#D95926", ... } — for anything that needs to color by
  # category without a second copy of the palette.
  def colors
    ::TransactionCategory::CATEGORIES.transform_keys(&:to_s)
  end

  # "" rather than a guess when the name is not in the vocabulary, so a typo
  # in a rule surfaces as an empty category instead of a plausible wrong one.
  # rubocop:disable Naming/PredicateMethod -- Arcana method names cannot carry `?`
  def valid(category)
    ::TransactionCategory.valid?(category)
  end
  # rubocop:enable Naming/PredicateMethod

  def default
    ::TransactionCategory::DEFAULT.to_s
  end

  # The merchant rules, owned by Rails rather than by a spell. The spell
  # that used to hold them is a one-line wrapper over this now, so
  # `Spellbook.TransactionCategory` keeps working for its callers.
  #
  # Falls back to "other" rather than "" deliberately: that IS what spell 454
  # returned, and the value goes straight into a summons a human is about to
  # confirm. `::TransactionCategory.for_merchant` answers nil for the unattended
  # callers, where a confident "other" would be worse than no answer.
  def match(merchant)
    ::TransactionCategory.for_merchant(merchant)&.to_s.presence || default
  end
end
