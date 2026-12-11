module Familiar
  # How strongly each thing that wants the pet's face wants it. The strongest
  # shows; the rest wait underneath and come back as stronger ones clear. The
  # hearth's hero (familiar/face_strength.js) and Familiar::HearthFace read the
  # same table, so a hearth opens wearing what its page will settle on.
  #
  # The mood sits in the middle. An idle mood wants nothing, so a dream's face
  # shows over it; a real mood outranks a dream but yields to a standing
  # condition. An omen or a dream can name its own strength (Arcana's `Strength`
  # argument) to sit anywhere on this scale - a dream that should beat a mood,
  # an omen that should give way to one.
  module FaceStrength
    module_function

    IDLE    = 0
    DREAM   = 10
    MOOD    = 40
    OMEN    = 50
    # The most an omen, mood or dream may be raised with.
    MAX     = 100
    # Familiar asleep (disconnected, or out of usage). Above anything a spell can
    # name, so nothing is ever shown over it.
    SLEEP   = 1000

    def mood(expression)
      Familiar::HearthFace.idle?(expression) ? IDLE : MOOD
    end

    # A named strength, or `fallback` when none was given. Zero and blank both
    # mean none, which is what an Arcana call passes in the slot it isn't using.
    def named(value, fallback)
      number = value.to_s.strip.presence&.to_f
      return fallback if number.nil? || number <= 0

      number.clamp(1, MAX)
    end
  end
end
