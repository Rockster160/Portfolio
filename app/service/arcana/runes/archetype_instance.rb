# Every archetype a person defines (Pet, Kennel) answers here. The method names
# come from the archetype's definition rather than from Ruby, so
# `whisper.sleep_form` or `whisper.nap_toggle!` is looked up in
# Enchantments::Definition and done by Enchantments::Engine.
class Arcana::Runes::ArchetypeInstance < Arcana::Runes::Base
  def transmute(value)
    case value
    when ::Instance then value
    when ::Hash
      id = value[:id] || value["id"]
      id.present? ? find_object(id: id) : value
    when ::Numeric then find_object(id: value)
    when ::String then value.blank? ? nil : ::Instance.named(@casting.user, value)
    else value
    end
  end

  def execute(line)
    line.objname.match?(/^[A-Z]/) ? class_method(line) : instance_method(line)
  end

  private

  def class_method(line)
    archetype = ::Archetype.named(@casting.user, line.objname)
    raise ::Arcana::CastError, "Class does not exist: `#{line.objname}`" if archetype.nil?

    args = evalargs(line.args)
    case line.methodname
    when :find then archetype.instances.find_by("lower(name) = ?", args.first.to_s.downcase)
    when :create then ::Enchantments::Engine.create!(@casting.user, archetype, args.first.to_s)
    when :all then archetype.instances.order(:name).to_a
    else
      method = archetype.spec.class_method(line.methodname)
      if method.nil?
        raise ::Arcana::CastError, "#{archetype.name} has no method `#{line.methodname}`"
      end

      call_method(nil, method, args)
    end
  end

  def instance_method(line)
    object = transmute(token_val(line.objname))
    object = find_object(id: object.id) if object.is_a?(::Instance)
    unless object.is_a?(::Instance)
      raise ::Arcana::CastError,
        "`#{line.objname}` holds no #{line.into} to call `#{line.methodname}` on"
    end

    engine = ::Enchantments::Engine.new(object)
    spec = engine.spec
    name = line.methodname.to_s
    args = evalargs(line.args)

    case name
    when "name" then object.name
    when "destroy!" then engine.destroy! && true
    when "shift!" then engine.shift!(args.first.to_s)
    when "timer" then engine.timer_due(args.first)
    when "setTimer!" then engine.set_timer!(args.first, @casting.transmute(args.second, :Date))
    when "moveTimer!" then engine.move_timer!(args.first, ::Enchantments::Duration.typed(args.second))
    when "skipTimer!" then engine.skip_timer!(args.first)
    when "restartTimer!" then engine.restart_timer!(args.first)
    when "reset!" then engine.reset_trait!(args.first) && object.reload
    else generated(engine, spec, object, name, args, line)
    end
  rescue ::Enchantments::Error => e
    raise ::Arcana::CastError, e.message
  end

  def generated(engine, spec, object, name, args, line)
    enchantment = spec.enchantments.find { |item| spec.form_getter(item["name"]) == name }
    return engine.current_form(enchantment["name"]) if enchantment

    enchantment = spec.enchantments.find { |item| spec.since_getter(item["name"]) == name }
    return engine.since(enchantment["name"]) if enchantment

    base = name.delete_suffix("?").delete_suffix("!")
    if name.end_with?("?") && (spec.form?(base) || spec.sign?(base))
      return engine.holds?(base)
    elsif name.end_with?("!") && spec.shift(base)
      return engine.shift!(base)
    elsif name.end_with?("!") && spec.trait(base)
      engine.set_trait!(base, args.first)
      return object.reload
    elsif spec.trait(name)
      return engine.arcana_trait(name)
    elsif (method = spec.arcana_method(name))
      return call_method(object, method, args)
    end

    raise ::Arcana::CastError, "#{object.archetype_name} has no method `#{line.methodname}`"
  end

  # An archetype's method is a sigil, cast with the instance it was
  # called on as `Keyword.Self` - or with none, for one called on the
  # archetype itself.
  def call_method(object, method, args)
    spell = @casting.user.spells.active.enabled.sigils.find_by(name: method["spell"])
    raise ::Arcana::CastError, "No sigil called `#{method["spell"]}`" if spell.nil?

    spell.execute(
      { params: args, self: object&.id },
      broadcast_spell: @casting.broadcast_spell, auth: :exec, auth_id: @casting.spell&.id, invoked_scope: :exec,
    )&.result
  end

  def find_object(id:)
    ::Instance.find_by(id: id, user_id: @casting.user.id)
  end
end
