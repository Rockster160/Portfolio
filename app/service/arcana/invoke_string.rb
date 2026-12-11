# An invocation written as one string in the attunement grammar, the only shape a
# Shortcut field can hand over: "garage:direction:open" or
# `complete-chore name:"8oz Water"`. The first term's head is the scope, which
# is all an attunement can match on; every `key:value` after it is the data.
class Arcana
  module InvokeString
    module_function

    # Returns [scope, data].
    def parse(str)
      terms = ::Tokenizer.split(str.to_s.strip)
      scope, *rest = ::Tokenizer.unescaped_split(terms.first.to_s, ":")
      paths = [rest, *terms.drop(1).map { |term| ::Tokenizer.unescaped_split(term, ":") }]

      [scope, paths.reduce({}) { |data, path| data.deep_merge(nest_path(path)) }]
    end

    # ["a", "b", "c"] -> { "a" => { "b" => "c" } }. A term with no value at all
    # ("garage open") names no key, so there is nothing to write it under and it
    # is dropped rather than guessed at.
    def nest_path(path)
      return {} if path.length < 2

      # `url:https\://example.com` — the escape is what kept the split off it, so
      # it has done its job and the value keeps the colon, not the backslash.
      value = ::Tokenizing::Breaker.unwrap(path.last).gsub("\\:", ":")
      path[..-2].reverse.reduce(value) { |nested, key| { key => nested } }
    end
  end
end
