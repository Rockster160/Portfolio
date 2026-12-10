# Every class a person defines (Pet, Kennel) answers here. The method names
# come from the class's definition rather than from Ruby, so `whisper.sleep_state`
# or `whisper.nap_toggle!` is looked up in StateMachines::Definition and done
# by StateMachines::Engine.
class Jil::Methods::StateObject < Jil::Methods::Base
  def cast(value)
    case value
    when ::JilObject then value
    when ::Hash
      id = value[:id] || value["id"]
      id.present? ? find_object(id: id) : value
    when ::Numeric then find_object(id: value)
    when ::String then value.blank? ? nil : ::JilObject.named(@jil.user, value)
    else value
    end
  end

  def execute(line)
    line.objname.match?(/^[A-Z]/) ? class_method(line) : instance_method(line)
  end

  private

  def class_method(line)
    klass = ::JilClass.named(@jil.user, line.objname)
    raise ::Jil::ExecutionError, "Class does not exist: `#{line.objname}`" if klass.nil?

    args = evalargs(line.args)
    case line.methodname
    when :find then klass.jil_objects.find_by("lower(name) = ?", args.first.to_s.downcase)
    when :create then ::StateMachines::Engine.create!(@jil.user, klass, args.first.to_s)
    when :all then klass.jil_objects.order(:name).to_a
    else
      method = klass.spec.class_method(line.methodname)
      raise ::Jil::ExecutionError, "#{klass.name} has no method `#{line.methodname}`" if method.nil?

      call_method(nil, method, args)
    end
  end

  def instance_method(line)
    object = cast(token_val(line.objname))
    object = find_object(id: object.id) if object.is_a?(::JilObject)
    unless object.is_a?(::JilObject)
      raise ::Jil::ExecutionError,
        "`#{line.objname}` holds no #{line.cast} to call `#{line.methodname}` on"
    end

    engine = ::StateMachines::Engine.new(object)
    spec = engine.spec
    name = line.methodname.to_s
    args = evalargs(line.args)

    case name
    when "name" then object.name
    when "destroy!" then engine.destroy! && true
    when "fire!" then engine.fire!(args.first.to_s)
    when "timer" then engine.timer_due(args.first)
    when "setTimer!" then engine.set_timer!(args.first, @jil.cast(args.second, :Date))
    when "moveTimer!" then engine.move_timer!(args.first, ::StateMachines::Duration.typed(args.second))
    when "skipTimer!" then engine.skip_timer!(args.first)
    when "restartTimer!" then engine.restart_timer!(args.first)
    when "reset!" then engine.reset_value!(args.first) && object.reload
    else generated(engine, spec, object, name, args, line)
    end
  rescue ::StateMachines::Error => e
    raise ::Jil::ExecutionError, e.message
  end

  def generated(engine, spec, object, name, args, line)
    machine = spec.machines.find { |item| spec.state_getter(item["name"]) == name }
    return engine.state(machine["name"]) if machine

    machine = spec.machines.find { |item| spec.since_getter(item["name"]) == name }
    return engine.since(machine["name"]) if machine

    base = name.delete_suffix("?").delete_suffix("!")
    if name.end_with?("?") && (spec.state?(base) || spec.check?(base))
      return engine.holds?(base)
    elsif name.end_with?("!") && spec.event(base)
      return engine.fire!(base)
    elsif name.end_with?("!") && spec.value(base)
      engine.set_value!(base, args.first)
      return object.reload
    elsif spec.value(name)
      return engine.jil_value(name)
    elsif (method = spec.jil_method(name))
      return call_method(object, method, args)
    end

    raise ::Jil::ExecutionError, "#{object.class_name} has no method `#{line.methodname}`"
  end

  # A class method is a function task, run with the instance it was called on
  # as `Keyword.Self` - or with none, for one called on the class itself.
  def call_method(object, method, args)
    task = @jil.user.tasks.active.enabled.functions.find_by(name: method["task"])
    raise ::Jil::ExecutionError, "No function task called `#{method["task"]}`" if task.nil?

    task.execute(
      { params: args, self: object&.id },
      broadcast_task: @jil.broadcast_task, auth: :exec, auth_id: @jil.task&.id, trigger_scope: :exec,
    )&.result
  end

  def find_object(id:)
    ::JilObject.find_by(id: id, user_id: @jil.user.id)
  end
end
