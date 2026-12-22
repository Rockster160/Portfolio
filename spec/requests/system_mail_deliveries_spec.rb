require "rails_helper"

RSpec.describe "System sent mail pages", type: :request do
  let(:user) { User.me }

  before { sign_in(user) }

  def delivery(subject, state:, **extra)
    MailDelivery.create!(
      kind:         :calendar_invite,
      state:        state,
      to_addresses: ["block@example.com"],
      subject:      subject,
      events:       [{ "state" => state.to_s, "at" => Time.current.iso8601(3) }],
      **extra,
    )
  end

  it "lists sent mail with where each got to, and narrows to the ones in trouble", :aggregate_failures do
    delivery("Tablet calendar", state: :delivered)
    delivery("Garden calendar", state: :bounced)

    get system_mail_deliveries_path
    expect(response.body).to include("Tablet calendar", "Delivered", "Garden calendar", "Bounced")

    get system_mail_deliveries_path(state: "trouble")
    expect(response.body).to include("Garden calendar")
    expect(response.body).not_to include("Tablet calendar")
  end

  it "searches by address or subject" do
    delivery("Tablet calendar", state: :sent)
    delivery("Garden calendar", state: :sent, to_addresses: ["mara@example.com"])

    get system_mail_deliveries_path(q: "mara@")

    expect(response.body).to include("Garden calendar")
    expect(response.body).not_to include("Tablet calendar")
  end

  it "shows one mail's error and what happened to it", :aggregate_failures do
    row = delivery(
      "Tablet calendar",
      state:         :failed,
      error_class:   "Net::SMTPAuthenticationError",
      error_message: "535 Authentication Credentials Invalid",
    )

    get system_mail_delivery_path(row)

    expect(response.body).to include("Net::SMTPAuthenticationError", "535 Authentication Credentials Invalid")
    expect(response.body).to include("Didn&#39;t send")
  end

  it "says a password reset's body wasn't kept" do
    row = delivery("Reset your password", state: :sent, kind: :password_reset, body_kept: false)

    get system_mail_delivery_path(row)

    expect(response.body).to include("Not kept")
  end
end
