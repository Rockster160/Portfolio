class CastWorker
  include Sidekiq::Worker

  # Should only be called independently, through the UI when clicking "Run"
  def perform(user_id, code, input_data, spell_id=nil, auth=nil, auth_id=nil, invoked_scope=nil)
    user = ::User.find(user_id)
    spell = spell_id ? ::Spell.find(spell_id) : nil

    ::Arcana.cast(
      user, code, input_data,
      spell: spell, auth: auth, auth_id: auth_id, invoked_scope: invoked_scope
    )
  end
end
