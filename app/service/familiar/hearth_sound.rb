module Familiar
  # A sound played on a hearth, sent to that hearth BY NAME. Only screens showing
  # that hearth play it, so another hearth watching the same groups, or any other
  # page left open, never takes it.
  #
  # A sound is the notes `beeps` plays in the browser, one after another:
  # `[milliseconds, hertz, volume, wave]`. A rest is a note at 0 Hz and 0
  # volume. Arcana builds them from SoundNote blocks (see Arcana::Runes::Sound).
  module HearthSound
    module_function

    WAVES = %w[sine square sawtooth triangle].freeze
    # Long enough for Happy Birthday twice over, short enough that a typo in a
    # loop can't hold a hearth's speaker for an hour.
    MAX_NOTES = 200
    MAX_MILLISECONDS = 10_000
    MAX_HERTZ = 20_000

    # One note, made safe to hand to the browser, or nil when there is nothing
    # to play or wait for.
    def note(value)
      duration, frequency, volume, wave = Array.wrap(value)
      duration = duration.to_f.round.clamp(0, MAX_MILLISECONDS)
      return if duration.zero?

      frequency = frequency.to_f.clamp(0, MAX_HERTZ)
      volume = volume.to_f.clamp(0, 1)
      return [duration, 0, 0, nil] if frequency.zero? || volume.zero?

      wave = wave.to_s.strip.downcase
      [duration, frequency, volume, WAVES.include?(wave) ? wave : WAVES.first]
    end

    # A whole sound: every note that survives `note`, in order.
    def notes(value)
      list = Array.wrap(value)
      # A lone note arrives as its own four numbers rather than a list of them.
      list = [list] if list.first.is_a?(::Numeric)
      list.filter_map { |entry| note(entry) }.first(MAX_NOTES)
    end

    # Plays `sound` on every hearth `name` points at (see HearthYell.hearths_for).
    # Returns the hearths it was sent to, none when there is nothing to play.
    def play!(user:, hearth:, sound:)
      played = notes(sound)
      return [] if played.none? { |entry| entry[1].positive? }

      ::Familiar::HearthYell.hearths_for(user, hearth).each { |target|
        data = { kind: :hearth_sound, conversation_id: target.id, notes: played }
        ::User.where(id: ::Familiar::HearthYell.viewer_ids(target)).find_each do |viewer|
          ::MonitorChannel.broadcast_to(viewer, { id: :familiar, channel: :familiar, data: data })
        end
      }
    end
  end
end
