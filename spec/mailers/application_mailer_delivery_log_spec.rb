require "rails_helper"

# Every send leaves a MailDelivery, settled by how the send went.
RSpec.describe ApplicationMailer, "delivery log" do
  let(:user) { create(:user) }

  def invite(**extra)
    described_class.calendar_invite(
      to:       "block@example.com",
      subject:  "Rocco added you to the Tablet calendar",
      body:     "Hi, you're on the Tablet calendar.",
      for_user: user,
      about:    user,
      **extra,
    )
  end

  it "records a send as sent, with who it went out for and what it was about", :aggregate_failures do
    message = invite.deliver_now
    row = MailDelivery.sole

    expect(row).to have_attributes(
      state:        "sent",
      kind:         "calendar_invite",
      user:         user,
      record:       user,
      from_address: "contact@ardesian.com",
      to_addresses: ["block@example.com"],
      subject:      "Rocco added you to the Tablet calendar",
      message_id:   message.message_id,
    )
    expect(row.sent_at).to be_present
    expect(row.events.pluck("state")).to eq(%w[sending sent])
    expect(row.raw.download).to include("you're on the Tablet calendar")
  end

  it "keeps no copy of a password reset, whose link signs whoever holds it in", :aggregate_failures do
    described_class.password_reset(to: "a@example.com", username: "a", link: "https://x/reset/secret", for_user: user).deliver_now
    row = MailDelivery.sole

    expect(row).to have_attributes(kind: "password_reset", state: "sent", body_kept: false)
    expect(row.raw).not_to be_attached
  end

  it "records a send the server refused as failed, and still raises to the caller", :aggregate_failures do
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::ReadTimeout)

    expect { invite.deliver_now }.to raise_error(Net::ReadTimeout)
    row = MailDelivery.sole
    expect(row).to have_attributes(state: "failed", error_class: "Net::ReadTimeout")
    expect(row.failed_at).to be_present
    expect(row.raw).not_to be_attached
  end

  it "sends the mail even when the log can't be written" do
    allow(MailDelivery).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "no table")

    expect { invite.deliver_now }.to change { ActionMailer::Base.deliveries.length }.by(1)
  end

  describe "through SMTP" do
    let(:smtp) { instance_double(Net::SMTP) }

    around { |example|
      described_class.delivery_method = :smtp
      begin
        example.run
      ensure
        described_class.delivery_method = :test
      end
    }

    before {
      allow_any_instance_of(MailDeliveries::Smtp).to receive(:start_smtp_session) { |_method, &session| session.call(smtp) }
    }

    it "keeps the id Amazon gave the mail, which its delivery reports are filed under", :aggregate_failures do
      allow(smtp).to receive(:sendmail).and_return(Net::SMTP::Response.parse("250 Ok 0100019abc-0001-000000"))

      invite.deliver_now

      expect(MailDelivery.sole).to have_attributes(
        state:          "sent",
        ses_message_id: "0100019abc-0001-000000",
        smtp_reply:     "250 Ok 0100019abc-0001-000000",
      )
    end

    it "records the SMTP error the server answered with", :aggregate_failures do
      refusal = Net::SMTPAuthenticationError.new(Net::SMTP::Response.parse("535 Authentication Credentials Invalid"))
      allow(smtp).to receive(:sendmail).and_raise(refusal)

      expect { invite.deliver_now }.to raise_error(Net::SMTPAuthenticationError)
      expect(MailDelivery.sole).to have_attributes(
        state:         "failed",
        error_class:   "Net::SMTPAuthenticationError",
        error_message: a_string_including("535"),
      )
    end
  end
end
