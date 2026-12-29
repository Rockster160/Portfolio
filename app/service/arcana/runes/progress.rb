class Arcana::Runes::Progress < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # [Progress]
  #   #set(String:"Name" Date:"Ends" Date?:"Starts" String?:"Icon" String?:"Color")::Hash
  #   #clear(String:"Name")::Boolean
  #   #list::Array

  # Puts a bar on the phone's Progress widget, or moves the one already there by this name.
  # It counts from `starts` (now, when blank) to `ends`.
  def set(name, ends, starts=nil, icon=nil, color=nil)
    ends = @casting.transmute(ends, :Date)
    starts = starts.present? ? @casting.transmute(starts, :Date) : ::Time.current
    raise ::Arcana::CastError, "A progress bar needs an end" if ends.nil?
    raise ::Arcana::CastError, "A progress bar has to end after it starts" if ends <= starts

    bar = find_or_build(name)
    bar.update!(
      title:     name.to_s.strip,
      starts_at: starts,
      ends_at:   ends,
      icon:      icon.presence&.to_s,
      color:     color.presence&.to_s,
    )
    bar.to_h
  end

  # Takes the bar off the widget. False when there was none showing.
  def clear(name) # rubocop:disable Naming/PredicateMethod
    bar = @casting.user.progress_bars.find_by(key: ::Progress::Bar.normalize_key(name))
    return false if bar&.starts_at.nil?

    bar.update!(starts_at: nil, ends_at: nil)
    true
  end

  # The bars showing now, soonest to end first.
  def list
    @casting.user.progress_bars.showing.order(:ends_at).map(&:to_h)
  end

  private

  def find_or_build(name)
    key = ::Progress::Bar.normalize_key(name)
    raise ::Arcana::CastError, "A progress bar needs a name" if key.nil?

    ::Progress::Bar.find_or_initialize_by(user: @casting.user, key: key)
  end
end
