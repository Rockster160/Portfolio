module JilClasses
  # The tasks listening to one `state-machine` trigger of an instance. A task
  # counts when its listener is on the `state-machine` scope, names the
  # instance or its class, and holds the trigger's own term (`on::napping`).
  # Read from the listener's terms rather than matched against a payload, so a
  # task that also asks about another machine (`place::home`) still shows.
  class Listeners
    SCOPE = ::StateMachines::TRIGGER_SCOPE.to_s

    def initialize(user, klass)
      @klass = klass
      @tasks = user.tasks.active.where("listener ILIKE ?", "#{SCOPE}%").order(:name).to_a
    end

    # `instance` is the instance the listener is written for, or the class's
    # name when it has none.
    def listener(instance, kind, name)
      "#{SCOPE}::#{instance} #{kind}::#{name}"
    end

    def tasks_for(instance, kind, name)
      names = [instance.to_s.downcase, @klass.name.downcase]
      @tasks.select { |task|
        terms = ::Jil::ListenerMatch.terms(task.listener)
        next false unless ::Jil::ListenerMatch.scope_of(task.listener) == SCOPE

        names_target = terms.any? { |term| term_value(term)&.downcase.in?(names) }
        names_target && terms.any? { |term| trigger_term?(term, kind, name) }
      }
    end

    private

    def term_value(term)
      term.to_s.split(/::?/, 2).last&.delete('"')
    end

    def trigger_term?(term, kind, name)
      term.to_s.match?(/\A#{Regexp.escape(kind.to_s)}::?"?#{Regexp.escape(name.to_s)}"?\z/i)
    end
  end
end
