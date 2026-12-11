class Incantation::Say < Incantation::Action
  def self.reserved_words
    [:say]
  end

  def attempt
    return unless valid_words?
    raise Incantation::Error.not_allowed unless @user&.admin?

    parse_text_words

    # Notify.say(@args) # Don't need to run this because the return here outputs to the same place
    @args
  end

  def valid_words?
    return false if @rx.match_any_words?(@msg, @current_reserved_words)

    @msg.match?(/^\s*say\b/i)
  end

  def parse_text_words
    @args = @msg.gsub(/^#{say_words} /i, "")
    @args = @args.squish.presence || ::Parsing::Text.im_here
  end

  def say_words
    @rx.words(*self.class.reserved_words)
  end
end
