module Enchantments
  # The wake-up an instance keeps scheduled arrives through Arcana.invoke like
  # any other vow. One string comparison for everything else.
  module Bus
    module_function

    def dispatch(user, scope, data)
      return unless scope.to_s == WAKE_SCOPE.to_s

      data = data.to_h.with_indifferent_access
      object = ::Instance.find_by(id: data[:object_id], user_id: user&.id)
      return if object.nil?

      Engine.new(object).refresh!
    rescue StandardError => e
      ::Arcana::Errors.report(e, user: user)
      nil
    end
  end
end
