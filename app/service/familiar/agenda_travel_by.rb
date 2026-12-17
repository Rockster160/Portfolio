module Familiar
  # How an agenda item's travel choice reads back to a person. The car is the
  # default and says nothing, so only a choice somebody made shows up.
  module AgendaTravelBy
    module_function

    PHRASES = {
      bike: "by bike",
      walk: "walking",
      none: "no travel",
      call: "a call",
    }.freeze

    def phrase(value)
      PHRASES[value.to_s.to_sym]
    end
  end
end
