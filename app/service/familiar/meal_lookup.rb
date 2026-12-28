module Familiar
  # A meal's calories come off the person's Meals page, where each food they
  # log already has its count. A change to a logged meal's items or calories
  # isn't made until that page has been read in the same turn, unless they
  # gave the count themselves.
  module MealLookup
    MEAL_KEYS = %w[Items Calories].freeze
    STATED = /\d+\s*(?:k?cals?|calories)\b/i

    def self.check!(payload, ctx)
      keys = payload[:data].to_h.keys.map(&:to_s)
      return unless keys.intersect?(MEAL_KEYS)
      return if ctx.called?(:show_builder) || ctx.said.match?(STATED)
      return unless MealBuilder.exists?(user: ctx.user)

      # A refusal reaches the model cut to 200 characters (Turn.resolve_failure).
      raise "Not changed: read their Meals page with show_builder for each food's calories, " \
            "then send the whole Items from it."
    end
  end
end
