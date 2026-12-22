module MailDeliveries
  # A message posted to us by Amazon SNS, checked to really be one before
  # anything reads it.
  #
  # The endpoint is public, so the check is the whole of its security: a forged
  # post could otherwise mark a mail delivered that never arrived. SNS signs
  # every message with a certificate it hosts itself; the signature is checked
  # against that certificate, fetched only from an SNS address, over a string
  # built from the signed fields in the order SNS documents. And only topics in
  # our own account are listened to.
  class SnsMessage
    class Invalid < StandardError; end

    # The AWS account Portfolio's mail goes through (SES in us-east-1).
    ACCOUNT = "833466556696".freeze
    TOPIC_RX = /\Aarn:aws:sns:[a-z0-9-]+:#{ACCOUNT}:[\w-]+\z/
    SNS_HOST_RX = /\Asns\.[a-z0-9-]+\.amazonaws\.com\z/

    # The fields each kind of message is signed over, in signing order.
    SIGNED = {
      "Notification"             => %w[Message MessageId Subject Timestamp TopicArn Type],
      "SubscriptionConfirmation" => %w[Message MessageId SubscribeURL Timestamp Token TopicArn Type],
      "UnsubscribeConfirmation"  => %w[Message MessageId SubscribeURL Timestamp Token TopicArn Type],
    }.freeze

    attr_reader :fields

    def initialize(body)
      @fields = JSON.parse(body.to_s)
      raise Invalid, "not an SNS message" unless @fields.is_a?(Hash)
    rescue JSON::ParserError
      raise Invalid, "not JSON"
    end

    def type = fields["Type"].to_s
    def id = fields["MessageId"].to_s
    def topic = fields["TopicArn"].to_s

    # The notification's own message, which for SES is the JSON of the report.
    def payload
      JSON.parse(fields["Message"].to_s)
    rescue JSON::ParserError
      {}
    end

    def verify!
      keys = SIGNED[type] or raise(Invalid, "unknown message type #{type.inspect}")
      raise Invalid, "topic #{topic.inspect} isn't ours" unless TOPIC_RX.match?(topic)

      digest = OpenSSL::Digest.new(fields["SignatureVersion"].to_s == "2" ? "SHA256" : "SHA1")
      signature = Base64.decode64(fields["Signature"].to_s)
      return self if certificate.public_key.verify(digest, signature, string_to_sign(keys))

      raise Invalid, "signature doesn't match"
    end

    # Subscribing the endpoint takes visiting the link SNS sends, which is only
    # ever one of its own.
    def confirm!
      url = sns_url(fields["SubscribeURL"])
      response = Net::HTTP.get_response(url)
      raise Invalid, "subscription confirm answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      self
    end

    private

    def string_to_sign(keys)
      keys.filter_map { |key| "#{key}\n#{fields[key]}\n" if fields.key?(key) }.join
    end

    def certificate
      url = sns_url(fields["SigningCertURL"])
      pem = Rails.cache.fetch("sns-signing-cert:#{url}", expires_in: 1.day) { Net::HTTP.get(url) }
      OpenSSL::X509::Certificate.new(pem)
    rescue OpenSSL::X509::CertificateError => e
      raise Invalid, "signing certificate unreadable: #{e.message}"
    end

    def sns_url(value)
      url = URI.parse(value.to_s)
      raise Invalid, "#{value.inspect} isn't an SNS address" unless url.is_a?(URI::HTTPS) && SNS_HOST_RX.match?(url.host)

      url
    rescue URI::InvalidURIError
      raise Invalid, "#{value.inspect} isn't an address"
    end
  end
end
