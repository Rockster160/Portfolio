module Castable
  extend ActiveSupport::Concern

  attr_accessor :cast_attrs

  def with_arcana_attrs(attrs={})
    @cast_attrs = attrs
    self
  end

  def [](key)
    return @cast_attrs[key] if @cast_attrs.is_a?(Hash) && @cast_attrs.key?(key)

    super
  end

  def dig(*keys)
    key, *rest = keys
    self[key]&.then { |v| rest.any? ? v&.dig(*rest) : v }
  end

  def merge(hash)
    @cast_attrs ||= {}
    @cast_attrs.merge!(hash)
    self
  end
end
