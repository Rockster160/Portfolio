class Arcana::Runes::Sound < Arcana::Runes::Base
  # [Sound]
  #   #new(content(SoundNote [SoundNote.beep SoundNote.rest]))
  #   .duration::Numeric // milliseconds, start to finish
  #
  # A Sound is the notes it plays in order, in the shape the browser's `beeps`
  # takes - see Familiar::HearthSound. Playing one is Familiar.sound, or a yell's
  # `sound`.

  def transmute(value)
    ::Familiar::HearthSound.notes(value)
  end

  def init(line)
    transmute(evalargs(line.args).first)
  end

  def duration(notes)
    transmute(notes).sum(&:first)
  end
end
