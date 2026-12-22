require "rails_helper"

RSpec.describe MailDeliveries::SesEvent do
  let(:user) { create(:user) }
  let!(:delivery) {
    MailDelivery.create!(
      user:           user,
      kind:           :compose,
      state:          :sent,
      from_address:   "rocco@ardesian.com",
      to_addresses:   ["one@example.com", "Two@example.com"],
      subject:        "Dinner",
      message_id:     "abc123@ardesian.com",
      ses_message_id: "ses-1",
    )
  }

  def mail_part(ses_id: "ses-1", message_id: nil)
    headers = message_id ? [{ "name" => "Message-ID", "value" => "<#{message_id}>" }] : []
    { "messageId" => ses_id, "headers" => headers }
  end

  def delivery_report(at: "2026-12-22T17:00:05.000Z", recipients: ["one@example.com", "two@example.com"])
    {
      "eventType" => "Delivery",
      "mail"      => mail_part,
      "delivery"  => { "timestamp" => at, "recipients" => recipients, "smtpResponse" => "250 2.0.0 OK" },
    }
  end

  def bounce(address)
    {
      "notificationType" => "Bounce",
      "mail"             => mail_part,
      "bounce"           => {
        "bounceType"        => "Permanent",
        "bounceSubType"     => "General",
        "timestamp"         => "2026-12-22T17:00:06.000Z",
        "bouncedRecipients" => [{ "emailAddress" => address, "diagnosticCode" => "550 5.1.1 no such user" }],
      },
    }
  end

  it "marks the mail delivered, when, and what the receiving server said", :aggregate_failures do
    described_class.apply(delivery_report)

    delivery.reload
    expect(delivery).to be_delivered
    expect(delivery.delivered_at).to eq(Time.zone.parse("2026-12-22T17:00:05Z"))
    expect(delivery.events.last).to include("state" => "delivered", "detail" => "250 2.0.0 OK")
  end

  it "finds a mail Amazon's id wasn't kept for by its Message-ID, and keeps the id", :aggregate_failures do
    delivery.update!(ses_message_id: nil)

    described_class.apply(delivery_report.merge("mail" => mail_part(ses_id: "ses-9", message_id: "abc123@ardesian.com")))

    expect(delivery.reload).to be_delivered
    expect(delivery.ses_message_id).to eq("ses-9")
  end

  it "shows a bounce for one recipient over the other's delivery, and says which", :aggregate_failures do
    described_class.apply(delivery_report(recipients: ["one@example.com"]))
    described_class.apply(bounce("two@example.com"))

    delivery.reload
    expect(delivery).to be_bounced
    expect(delivery.recipients["one@example.com"]).to include("state" => "delivered")
    expect(delivery.recipients["two@example.com"]).to include(
      "state"  => "bounced",
      "detail" => "Permanent bounce · General · 550 5.1.1 no such user",
    )
  end

  it "doesn't let a delay that arrives late undo a delivery" do
    described_class.apply(delivery_report)
    described_class.apply({
      "eventType"     => "DeliveryDelay",
      "mail"          => mail_part,
      "deliveryDelay" => { "delayType" => "MailboxFull", "delayedRecipients" => [{ "emailAddress" => "one@example.com" }] },
    })

    expect(delivery.reload).to be_delivered
  end

  it "writes a report Amazon sends twice only once" do
    2.times { described_class.apply(delivery_report, ref: "sns-7") }

    expect(delivery.reload.events.count { |event| event["state"] == "delivered" }).to eq(1)
  end

  it "leaves mail it has no row for alone" do
    expect(described_class.apply(delivery_report.merge("mail" => mail_part(ses_id: "someone-else")))).to be_nil
  end
end
