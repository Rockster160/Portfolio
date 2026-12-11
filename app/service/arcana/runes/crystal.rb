# A person's crystals: small named stores of values a spell keeps between casts, like the battery
# level a phone last reported (`Crystal.read("battery", "level")`).
class Arcana::Runes::Crystal < Arcana::Runes::Base
  def read(key, var)
    @casting.user.crystals.dig(key, var)
  end

  def write(key, var, val)
    @casting.user.crystals.dig_set(*[key, var].compact_blank, val) && val
  end

  def clear(key, var)
    crystal = @casting.user.crystals.find_by(key: key)
    return true if crystal.nil?
    return crystal.destroy && true if var.blank?

    data = crystal.data || {}
    data.delete(var.to_s)
    data.delete(var.to_s.to_sym)
    crystal.update(data: data)
    true
  end
end
