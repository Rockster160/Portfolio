# Archetypes and their enchantments. An archetype declares traits,
# enchantments, shifts, signs, timers and methods; an instance (Instance) holds
# which form each enchantment is in. Every change goes through
# Enchantments::Engine, which writes the new form, re-arms the timers and
# invokes the `enchantment` scope for ordinary Spells to attune to. Nothing
# here runs Arcana code of its own.
module Enchantments
  class Error < ::StandardError; end

  INVOKE_SCOPE = :enchantment
  # The one vow an instance keeps armed for its next timer or
  # `held for` moment. Nothing attunes to it but Enchantments::Bus.
  WAKE_SCOPE = :"enchantment-wake"

  # Keys every invocation payload carries, so no form, sign or enchantment may
  # take one as its name.
  RESERVED_NAMES = %w[
    all
    archetype
    changed
    create
    destroy
    due
    enchantment
    entered
    find
    form
    from
    instance
    moveTimer
    name
    off
    on
    reset
    restartTimer
    self
    setTimer
    shift
    sign
    since
    skipTimer
    timer
    to
  ].freeze

  # Built-in Arcana types that are not method classes but still can't be shadowed.
  RESERVED_CLASSES = %w[
    Any None Text Keyval Slider Duration Sigil Object Self Enchantment
  ].freeze

  NAME_RX = /\A[a-z][a-z0-9_]*\z/
end
