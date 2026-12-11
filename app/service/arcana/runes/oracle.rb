class Arcana::Runes::Oracle < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # [Oracle]
  #   #connection("Cipher" TAB String)
  #   .ask(Text)::String
  #   .askJson(Text)::Hash
  #   .consult(String:"Oracle" BR Text)::String
  #   .consultJson(String:"Oracle" BR Text)::Hash

  # Shaped like Oauth.connection: a handle the other calls go through. It holds
  # the cipher's NAME only — the key is read at request time, so it never sits
  # in the run's variables or output.
  def connection(cipher_name)
    { cipher: cipher_name }
  end

  def ask(oracle, text)
    request(oracle, text)
  end

  def askJson(oracle, text) # rubocop:disable Naming/MethodName
    request(oracle, text, json: true)
  end

  # An oracle's instructions go in as the system message and `text` as the
  # user's, so the saved part steers and the passed part is what it's about.
  def consult(oracle, name, text)
    request(oracle, text, instructions: find_oracle(name).instructions)
  end

  def consultJson(oracle, name, text) # rubocop:disable Naming/MethodName
    request(oracle, text, instructions: find_oracle(name).instructions, json: true)
  end

  private

  def request(oracle, text, instructions: nil, json: false)
    ::OracleRequest.call(key_for(oracle), text, instructions: instructions, json: json, user: @casting.user)
  rescue ::OracleRequest::Error => e
    raise ::Arcana::CastError, e.message
  end

  def key_for(oracle)
    name = transmute(oracle).with_indifferent_access[:cipher]
    cipher = @casting.user.ciphers.named(name)
    raise ::Arcana::CastError, "No cipher named \"#{name}\" - add it at /arcana/ciphers" if cipher.nil?

    cipher.value
  end

  def find_oracle(name)
    @casting.user.oracles.named(name) || raise(::Arcana::CastError, "No oracle named \"#{name}\"")
  end
end
