module StateMachines
  # The wake-up an instance keeps scheduled arrives on the trigger bus like
  # any other scheduled trigger. One string comparison for everything else.
  module Bus
    module_function

    def dispatch(user, trigger, data)
      return unless trigger.to_s == WAKE_SCOPE.to_s

      data = data.to_h.with_indifferent_access
      object = ::JilObject.find_by(id: data[:object_id], user_id: user&.id)
      return if object.nil?

      Engine.new(object).refresh!
    rescue StandardError => e
      ::Jil::Errors.report(e, user: user)
      nil
    end
  end
end
