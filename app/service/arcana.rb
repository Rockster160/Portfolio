class Arcana
  # Runs Arcana code as the person. See Arcana::Casting.call for the options.
  def self.cast(user, code, input_data={}, **)
    ::Arcana::Casting.call(user, code, input_data, **)
  end

  # Sets off every spell attuned to `scope`. `data` can be "something:nested:value" or a hash.
  def self.invoke(user, scope, data={}, auth: :invoke, auth_id: nil)
    ::Arcana::Casting.invoke(user, scope, data, auth: auth, auth_id: auth_id)
  end
end
