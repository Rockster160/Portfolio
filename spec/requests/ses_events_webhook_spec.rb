require "rails_helper"

RSpec.describe "SES delivery reports webhook", type: :request do
  let!(:delivery) {
    MailDelivery.create!(
      kind:           :calendar_invite,
      state:          :sent,
      to_addresses:   ["block@example.com"],
      subject:        "Added to the Tablet calendar",
      message_id:     "m1@ardesian.com",
      ses_message_id: "ses-1",
    )
  }
  let(:report) {
    {
      "eventType" => "Delivery",
      "mail"      => { "messageId" => "ses-1" },
      "delivery"  => { "timestamp" => "2026-12-22T17:00:05.000Z", "recipients" => ["block@example.com"] },
    }
  }

  before { serve_sns_certificate }

  def post_sns(fields)
    post "/webhooks/ses_events", params: fields.to_json, headers: { "Content-Type" => "text/plain" }
  end

  it "files a signed report on the mail it's about", :aggregate_failures do
    post_sns(sns_signed({ "Message" => report.to_json }))

    expect(response).to have_http_status(:ok)
    expect(delivery.reload).to be_delivered
  end

  it "refuses a report that isn't signed by SNS, and changes nothing", :aggregate_failures do
    forged = sns_signed({ "Message" => report.to_json }, with: OpenSSL::PKey::RSA.new(2048))

    post_sns(forged)

    expect(response).to have_http_status(:forbidden)
    expect(delivery.reload).to be_sent
  end

  it "confirms the subscription SNS asks it to" do
    confirm = "https://sns.us-east-1.amazonaws.com/?Action=ConfirmSubscription&Token=t"
    allow(Net::HTTP).to receive(:get_response).and_return(Net::HTTPOK.new("1.1", "200", "OK"))

    post_sns(sns_signed({ "Type" => "SubscriptionConfirmation", "Token" => "t", "SubscribeURL" => confirm }))

    expect(Net::HTTP).to have_received(:get_response).with(URI.parse(confirm))
  end
end
