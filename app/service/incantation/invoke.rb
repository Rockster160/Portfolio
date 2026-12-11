class Incantation::Invoke < Incantation::Action
  # "trigger" invokes too: it is still the word people reach for.
  VERBS = %i[invoke trigger].freeze

  def self.reserved_words
    VERBS
  end

  def attempt
    return unless valid_words?
    raise Incantation::Error.not_allowed unless @user&.admin?

    raw = @msg.sub(/^\s*(#{VERBS.join("|")})\s+/i, "").squish
    return "What should I invoke?" if raw.blank?

    # Split on first colon to separate scope from data
    # "whisper-quiet-mode" → scope="whisper-quiet-mode", data={}
    # "my-scope:awesome sauce" → scope="my-scope", data={data: "awesome sauce"}
    scope, raw_data = raw.split(":", 2)
    data = raw_data.present? ? ::Tokenizing::InvokeData.parse(raw_data, as: @user) : {}

    ::Arcana.invoke(@user, scope.strip, data, auth: :words)
    "Invoked #{scope.strip}"
  end

  def valid_words?
    return false if @rx.match_any_words?(@msg, @current_reserved_words)

    @msg.match?(/^\s*(#{VERBS.join("|")})\b/i)
  end
end
