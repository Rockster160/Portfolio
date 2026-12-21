# What this process's environment holds for a variable, in a form that can be
# compared without being seen: `unset`, `empty`, or an HMAC-SHA256 of the value
# under the caller's secret, cut to 16 hex characters. `env-fingerprint` on the
# laptop asks the running app for these, because the dotenv files only say what
# the next start will read: a value set elsewhere wins over them, and a file
# changed since the last restart hasn't been read yet.
module EnvFingerprint
  NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/
  MOST_NAMES = 50
  # The secret keeps a short value from being guessed back from its fingerprint,
  # so one that could itself be guessed is refused.
  SECRET_LENGTH = 32

  def self.of(value, secret)
    return :unset if value.nil?
    return :empty if value.empty?

    OpenSSL::HMAC.hexdigest("SHA256", secret, value)[0, 16]
  end

  # Why the names and secret can't be answered, or nil when they can.
  def self.refusal(names, secret)
    return "Name at least one variable" if names.empty?
    return "At most #{MOST_NAMES} names at once" if names.length > MOST_NAMES
    return "Not variable names: #{names.grep_v(NAME).join(", ")}" if names.grep_v(NAME).any?

    "The secret needs #{SECRET_LENGTH} characters or more" if secret.length < SECRET_LENGTH
  end

  def self.for(names, secret, env: ENV) = names.index_with { |name| of(env[name], secret) }
end
