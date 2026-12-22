require "rails_helper"

RSpec.describe MailDeliveries::SnsMessage do
  before { serve_sns_certificate }

  def signed(fields, version: "1", with: sns_key)
    sns_signed({ "MessageId" => "sns-1", "Message" => { "eventType" => "Delivery" }.to_json }.merge(fields), version: version, with: with)
  end

  def verify(fields)
    described_class.new(fields.to_json).verify!
  end

  it "accepts a notification SNS signed, in either signature version", :aggregate_failures do
    expect(verify(signed({})).payload).to eq("eventType" => "Delivery")
    expect(verify(signed({}, version: "2")).id).to eq("sns-1")
  end

  it "accepts a signed subscription confirmation" do
    fields = signed({ "Type" => "SubscriptionConfirmation", "Token" => "t", "SubscribeURL" => "https://sns.us-east-1.amazonaws.com/?Action=ConfirmSubscription" })

    expect(verify(fields).type).to eq("SubscriptionConfirmation")
  end

  it "refuses a message whose contents changed after signing" do
    fields = signed({}).merge("Message" => { "eventType" => "Bounce" }.to_json)

    expect { verify(fields) }.to raise_error(described_class::Invalid, /signature/)
  end

  it "refuses a message signed by some other key" do
    expect { verify(signed({}, with: OpenSSL::PKey::RSA.new(2048))) }.to raise_error(described_class::Invalid)
  end

  it "refuses a topic outside our account, however well signed" do
    fields = signed({ "TopicArn" => "arn:aws:sns:us-east-1:111122223333:portfolio-ses-events" })

    expect { verify(fields) }.to raise_error(described_class::Invalid, /isn't ours/)
  end

  it "never fetches a signing certificate from anywhere but SNS", :aggregate_failures do
    urls = [
      "https://evil.example/cert.pem",
      "http://sns.us-east-1.amazonaws.com/cert.pem",
      "https://sns.us-east-1.amazonaws.com.evil.example/cert.pem",
    ]
    urls.each { |url|
      expect { verify(signed({ "SigningCertURL" => url })) }.to raise_error(described_class::Invalid, /SNS address/)
    }
  end

  it "refuses a body that isn't an SNS message", :aggregate_failures do
    expect { described_class.new("hello").verify! }.to raise_error(described_class::Invalid)
    expect { verify({ "Type" => "Notification" }) }.to raise_error(described_class::Invalid)
  end

  it "confirms a subscription only through an SNS address", :aggregate_failures do
    good = "https://sns.us-east-1.amazonaws.com/?Action=ConfirmSubscription&Token=t"
    allow(Net::HTTP).to receive(:get_response).with(URI.parse(good)).and_return(Net::HTTPOK.new("1.1", "200", "OK"))

    expect { described_class.new({ "SubscribeURL" => good }.to_json).confirm! }.not_to raise_error
    expect {
      described_class.new({ "SubscribeURL" => "https://evil.example/confirm" }.to_json).confirm!
    }.to raise_error(described_class::Invalid)
  end
end
