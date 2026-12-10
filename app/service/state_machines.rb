# Jil classes and their state machines. A class declares values, machines,
# events, checks, timers and methods; an instance (JilObject) holds where each
# machine is. Every change goes through StateMachines::Engine, which writes the
# new state, re-arms the timers and fires `state-machine` triggers for ordinary
# Jil tasks to listen on. Nothing here runs Jil code of its own.
module StateMachines
  class Error < ::StandardError; end

  TRIGGER_SCOPE = :"state-machine"
  # The one scheduled trigger an instance keeps armed for its next timer or
  # `held for` moment. Nothing listens to it but StateMachines::Bus.
  WAKE_SCOPE = :"state-machine-wake"

  # Keys every trigger payload carries, so no state, check or machine may take
  # one as its name.
  RESERVED_NAMES = %w[
    all
    changed
    check
    class
    create
    destroy
    due
    entered
    event
    find
    fire
    from
    instance
    machine
    moveTimer
    name
    off
    on
    reset
    restartTimer
    self
    setTimer
    since
    skipTimer
    state
    timer
    to
  ].freeze

  # Built-in Jil types that are not method classes but still can't be shadowed.
  RESERVED_CLASSES = %w[
    Any None Text Keyval Slider Duration Function Object Self StateMachine
  ].freeze

  NAME_RX = /\A[a-z][a-z0-9_]*\z/
end
