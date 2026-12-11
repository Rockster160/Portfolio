class MeCrystal
  def self.get(key)
    User.me.crystals.get(key)
  end

  def self.set(key, val)
    User.me.crystals.set(key, val)
  end
end
