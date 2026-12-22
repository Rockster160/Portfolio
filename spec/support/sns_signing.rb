# Signs SNS messages the way Amazon does, with a key and certificate of the
# spec's own, and serves that certificate from an SNS address.
module SnsSigning
  SNS_CERT_URL = "https://sns.us-east-1.amazonaws.com/SimpleNotificationService-spec.pem".freeze
  SNS_TOPIC = "arn:aws:sns:us-east-1:833466556696:portfolio-ses-events".freeze

  def sns_key
    @sns_key ||= OpenSSL::PKey::RSA.new(2048)
  end

  def sns_certificate
    @sns_certificate ||= OpenSSL::X509::Certificate.new.tap { |cert|
      cert.version = 2
      cert.serial = 1
      cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=sns.amazonaws.com")
      cert.public_key = sns_key.public_key
      cert.not_before = 1.hour.ago
      cert.not_after = 1.hour.from_now
      cert.sign(sns_key, OpenSSL::Digest.new("SHA256"))
    }
  end

  def serve_sns_certificate
    allow(Net::HTTP).to receive(:get).with(URI.parse(SNS_CERT_URL)).and_return(sns_certificate.to_pem)
  end

  def sns_signed(fields={}, version: "1", with: sns_key)
    fields = {
      "Type"             => "Notification",
      "MessageId"        => "sns-#{SecureRandom.hex(4)}",
      "TopicArn"         => SNS_TOPIC,
      "Message"          => "{}",
      "Timestamp"        => Time.current.utc.iso8601(3),
      "SignatureVersion" => version,
      "SigningCertURL"   => SNS_CERT_URL,
    }.merge(fields.stringify_keys)
    keys = MailDeliveries::SnsMessage::SIGNED.fetch(fields["Type"])
    text = keys.filter_map { |name| "#{name}\n#{fields[name]}\n" if fields.key?(name) }.join
    digest = OpenSSL::Digest.new(version == "2" ? "SHA256" : "SHA1")
    fields.merge("Signature" => Base64.strict_encode64(with.sign(digest, text)))
  end
end

RSpec.configure { |config| config.include(SnsSigning) }
