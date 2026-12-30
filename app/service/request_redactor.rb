# Blanks the credentials out of a request before it is saved in `log_trackers`.
# Names stay and only values are replaced, so a row still shows that a cookie or
# a token was sent. Anything that holds no credential comes back untouched.
module RequestRedactor
  module_function

  MARKER = "[[REDACTED]]".freeze
  # Stands in for a whole body that names a credential but can't be parsed, so
  # there is no telling where the value starts and ends.
  WITHHELD = "[[REDACTED BODY]]".freeze

  # Matched anywhere in a name, on top of `config.x.sensitive_parameters`.
  EXTRA_NAMES = [
    :authorization,
    :passwd,
    :passcode,
    :credential,
    :private_key,
    :access_key,
    :code_verifier,
    :jwt,
  ].freeze
  # These only count as the last word of a name: `auth` and `x_signature` are
  # credentials, `auth_type` and `SignatureVersion` are not.
  LAST_WORDS = ["auth", "pass", "signature"].freeze
  # A name this short turns up inside ordinary ones (`businessName` holds "ssn"),
  # so it has to be a word of its own.
  SHORT_NAME = 4

  CREDENTIAL_HEADERS = /COOKIE|CSRF|JWT|AMZN_GAT_DATA/
  URL_HEADERS = /\A(?:REQUEST_URI|REQUEST_PATH|PATH_INFO|ORIGINAL_FULLPATH|HTTP_REFERER)\z/
  ROUTING_PARAMS = ["controller", "action", "format"].freeze

  # An OAuth `code` is a credential, but `code` is also what a spell's source is
  # called. Only a long one sent along with `state` is the former.
  OAUTH_CODE_LENGTH = 16

  # `name=value` inside a link, wherever the link is.
  LINK_PAIR = /(?<=[?&#])([^=&?#\s"'<>\\]+)=([^&#\s"'<>\\]+)/
  # `"name": "value"` or `"name"=>"value"` in text that isn't valid JSON.
  QUOTED_PAIR = /("[\w.-]+"\s*(?::|=>)\s*)"((?:[^"\\]|\\.)*)"?/m
  LINK_PASSWORD = %r{(://[^\s/:@"']*:)[^\s/@"']+(?=@)}
  BEARER = %r{\b(Bearer\s+)[\w.~+/=-]{16,}}i
  JWT = /\beyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]*/

  # Takes and returns plain values: `headers` and `params` are hashes, `body` is
  # the raw string. A field that can't be worked out is withheld, never saved raw.
  def row(headers:, params:, body:, url:)
    content_type = headers["CONTENT_TYPE"] if headers.is_a?(::Hash)
    clean_body = guard(body) { redact_body(body, content_type) }

    {
      headers: guard(headers) {
        redact_headers(headers) { |raw| raw == body ? clean_body : redact_body(raw, content_type) }
      },
      params:  guard(params) { redact_params(params) },
      body:    clean_body,
      url:     guard(url) { redact_url(url) },
    }
  end

  def guard(value)
    value.nil? ? nil : yield
  rescue StandardError
    WITHHELD
  end

  def redact_headers(env)
    env.to_h { |key, value|
      name = key.to_s
      clean = (
        if name.match?(CREDENTIAL_HEADERS) || sensitive?(name)
          mask(value)
        elsif !value.is_a?(::String)
          redact_value(value)
        elsif name == "RAW_POST_DATA"
          yield(value)
        elsif name == "QUERY_STRING"
          redact_form(value)
        elsif name.match?(URL_HEADERS)
          redact_url(value)
        else
          redact_text(value)
        end
      )
      [name, clean]
    }
  end

  # A JSON body sent as a form arrives as one long key, cut wherever it held an
  # `=` or an `&`, so the pieces can't be told apart from each other.
  def redact_params(params)
    if params.keys.any? { |key| garbled?(key.to_s) }
      return params.to_h.slice(*ROUTING_PARAMS).merge(MARKER => MARKER)
    end

    redact_value(params)
  end

  def redact_body(raw, content_type=nil)
    return raw if raw.blank?

    text = utf8(raw)
    json = parse_json(text)
    clean = (
      if json
        rewrite_json(text, json)
      elsif form?(text, content_type)
        garbled_form?(text) ? WITHHELD : redact_form(text)
      else
        names_credential?(text) ? WITHHELD : redact_text(text)
      end
    )
    clean == text ? raw : clean
  end

  # Query strings and form bodies. Untouched pairs keep their exact encoding.
  def redact_form(raw)
    text = utf8(raw)
    pairs = text.split("&", -1).map { |pair| pair.partition("=") }
    oauth = pairs.any? { |key, _, _| key == "state" }
    clean_pairs = pairs.map { |key, equals, value|
      name = decode(key)
      garbled?(name) ? MARKER : "#{key}#{equals}#{redact_pair(name, value, oauth: oauth)}"
    }

    clean = clean_pairs.join("&")
    clean == text ? raw : clean
  end

  def redact_pair(name, value, oauth: false)
    plain = decode(value)
    owner = name.split(/[\[\]]+/).find { |part| sensitive?(part) }
    if owner
      return mask(plain, name: owner) == plain ? value : MARKER
    end
    return MARKER if oauth && oauth_code?(name, plain)

    clean = redact_string(plain)
    clean == plain ? value : ::URI.encode_www_form_component(clean)
  end

  def redact_url(raw)
    text = utf8(raw)
    path, question, query = text.partition("?")
    path = path.gsub(LINK_PASSWORD) { "#{::Regexp.last_match(1)}#{MARKER}" }
    path_patterns.each { |pattern| path = path.sub(pattern) { "#{::Regexp.last_match(1)}#{MARKER}" } }
    clean = "#{path}#{question}#{redact_form(query)}"
    clean == text ? raw : clean
  end

  def redact_value(value)
    case value
    when ::Hash
      oauth = value["state"].is_a?(::String)
      value.to_h { |key, inner|
        name = key.to_s
        secret = sensitive?(name) || (oauth && oauth_code?(name, inner))
        [name, secret ? mask(inner, name: name) : redact_value(inner)]
      }
    when ::Array then value.map { |inner| redact_value(inner) }
    when ::String then redact_string(value)
    else value
    end
  end

  # Everything under a credential's name goes. Blanks and booleans say whether
  # one was sent, and `input_tokens: 120` is a count.
  def mask(value, name: nil)
    case value
    when ::Hash then value.to_h { |key, inner| [key.to_s, mask(inner, name: name)] }
    when ::Array then value.map { |inner| mask(inner, name: name) }
    when nil, true, false, "" then value
    else
      count = words(name).include?("tokens") && value.to_s.match?(/\A\d{1,9}\z/)
      count ? value : MARKER
    end
  end

  def redact_string(raw)
    json = parse_json(utf8(raw))
    json ? rewrite_json(raw, json) : redact_text(raw)
  end

  # The original text when nothing in it needed blanking, spacing and all.
  def rewrite_json(text, json)
    clean = redact_value(json)
    clean == json ? text : ::JSON.generate(clean)
  end

  def redact_text(raw)
    text = utf8(raw)
    clean = text.gsub(LINK_PAIR) {
      name, value = ::Regexp.last_match(1), ::Regexp.last_match(2)
      "#{name}=#{redact_pair(decode(name), value)}"
    }
    clean = clean.gsub(QUOTED_PAIR) { |pair|
      lead, value = ::Regexp.last_match(1), ::Regexp.last_match(2)
      value.present? && sensitive?(lead) ? "#{lead}\"#{MARKER}\"" : pair
    }
    clean = clean.gsub(LINK_PASSWORD) { "#{::Regexp.last_match(1)}#{MARKER}" }
    clean = clean.gsub(BEARER) { "#{::Regexp.last_match(1)}#{MARKER}" }
    clean = clean.gsub(JWT, MARKER)
    clean == text ? raw : clean
  end

  def oauth_code?(name, value)
    name == "code" && value.is_a?(::String) && value.length >= OAUTH_CODE_LENGTH
  end

  def sensitive?(name)
    parts = words(name)
    last_word = parts.grep_v(/\A\d+\z/).last
    parts.join.match?(long_names) || parts.intersect?(short_names) || last_word.in?(LAST_WORDS)
  end

  def words(name)
    name.to_s.gsub(/([a-z\d])([A-Z])/, "\\1_\\2").downcase.scan(/[a-z]+|\d+/)
  end

  # Whether free text talks about a credential at all.
  def names_credential?(text)
    plain = text.gsub(/\\u00(\h\h)/) { [::Regexp.last_match(1)].pack("H2") }.scrub
    plain.delete("_\\-").match?(long_names) || plain.match?(short_name_pair)
  end

  def garbled?(name)
    name.match?(/["{}]|[:,]\s/) && names_credential?(name)
  end

  def garbled_form?(text)
    text.split("&").any? { |pair| garbled?(decode(pair.partition("=").first)) }
  end

  def form?(text, content_type)
    return false if text.lstrip.start_with?("{", "[", "<")
    return true if content_type.to_s.include?("x-www-form-urlencoded")

    content_type.blank? && text.match?(/\A[^\s"{}<>=&]+=[^\s"{}<>]*\z/)
  end

  # Only containers: a bare string or number has no names to look for.
  def parse_json(text)
    ::JSON.parse(text) if text.match?(/\A\s*[{\[]/)
  rescue ::JSON::ParserError
    nil
  end

  def utf8(raw)
    text = raw.encoding == ::Encoding::UTF_8 ? raw : raw.dup.force_encoding(::Encoding::UTF_8)
    text.valid_encoding? ? text : text.scrub
  end

  def decode(text)
    utf8(text.tr("+", " ").b.gsub(/%(\h\h)/) { [::Regexp.last_match(1)].pack("H2") })
  end

  def names
    @names ||= (Rails.application.config.x.sensitive_parameters + EXTRA_NAMES).map(&:to_s)
  end

  def long_names
    @long_names ||= (
      long = names.select { |name| name.length > SHORT_NAME }
      ::Regexp.new(long.map { |name| name.delete("_") }.join("|"), ::Regexp::IGNORECASE)
    )
  end

  def short_names
    @short_names ||= names.select { |name| name.length <= SHORT_NAME }
  end

  def short_name_pair
    @short_name_pair ||= /(?<![a-z])(?:#{(short_names + LAST_WORDS).join("|")})["'\s]*[:=]/i
  end

  # Paths that carry a token as a segment (`/scan/:token`), read off the routes
  # so a new one is covered as soon as it exists.
  def path_patterns
    @path_patterns ||= Rails.application.routes.routes.flat_map { |route|
      route.required_parts.grep(method(:sensitive?)).map { |part| path_pattern(route, part) }
    }.uniq
  end

  def path_pattern(route, part)
    before = route.path.spec.to_s.delete("()").partition(/:#{part}\b/).first
    lead = before.split(/:\w+/, -1).map { |piece| ::Regexp.escape(piece) }.join("[^/]+")
    segment = route.requirements[part] || %r{[^/?]{8,}}
    %r{\A((?:https?://[^/]+)?#{lead})#{segment}}
  end
end
