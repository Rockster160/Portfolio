class Arcana::Runes::Spell < Arcana::Runes::Base
  def transmute(value)
    case value
    when ::Spell then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Spell.new, @casting.transmute(value, :Hash))
    end
  end

  def find(id)
    @casting.user.spells.active.find_by(id: id)
  end

  def search(q, limit, order)
    # id
    # code
    # prophecy
    # enabled
    # attunement
    # name
    # next_cast_at
    # uuid
    limit = (limit.presence || 50).to_i.clamp(1..100)
    scoped = @casting.user.spells.active.page(1).per(limit)
    scoped = scoped.where(user: @casting.user)

    scoped = scoped.enabled.where.not(next_cast_at: nil) # TODO: Allow `q` to modify this filter

    scoped = scoped.order(next_cast_at: order) if [:asc, :desc].include?(order.to_s.downcase.to_sym)
    scoped
  end

  def id(spell_data)
    spell(spell_data).id
  end

  def name(spell_data)
    spell(spell_data).name
  end

  def uuid(spell_data)
    spell(spell_data).uuid
  end

  def next_cast_at(spell_data)
    spell(spell_data).next_cast_at
  end

  private

  def spell(spell_data)
    return spell_data if spell_data.is_a?(::Spell)

    @casting.user.spells.active.find_by(id: transmute(spell_data)[:id])
  end
end
