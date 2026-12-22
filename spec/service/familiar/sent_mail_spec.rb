require "rails_helper"

RSpec.describe "check_sent_mail talent" do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }
  let(:talent) { Familiar::Talents[:check_sent_mail] }

  def run(payload={})
    ctx = Familiar::TalentContext.new(user, conversation: conversation)
    confirm = talent[:confirm].call(payload, ctx)
    talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
  end

  def sent(to, subject, state: :sent, owner: user, **extra)
    MailDelivery.create!(user: owner, kind: :calendar_invite, state: state, to_addresses: [to], subject: subject, **extra)
  end

  it "answers with where each of their mails got to, and nobody else's", :aggregate_failures do
    sent("block@example.com", "Tablet calendar", state: :delivered)
    sent("other@example.com", "Not theirs", owner: create(:user))

    mail = run[:mail]

    expect(mail.pluck(:subject)).to eq(["Tablet calendar"])
    expect(mail.first).to include(state: "Delivered", what: "Calendar welcome", to: ["block@example.com"])
  end

  it "finds mail to someone by their username" do
    create(:user, username: "Block", email: "block@example.com")
    sent("block@example.com", "Tablet calendar")
    sent("mara@example.com", "Garden calendar")

    expect(run(to: "block")[:mail].pluck(:subject)).to eq(["Tablet calendar"])
  end

  it "gives the reason a mail didn't go out", :aggregate_failures do
    sent("block@example.com", "Tablet calendar", state: :failed, error_class: "Net::SMTPAuthenticationError", error_message: "535 Authentication Credentials Invalid")
    sent(
      "mara@example.com",
      "Garden calendar",
      state:  :bounced,
      events: [{ "state" => "bounced", "at" => Time.current.iso8601, "detail" => "550 5.1.1 no such user" }],
    )

    trouble = run[:mail].to_h { |row| [row[:subject], row[:trouble]] }

    expect(trouble["Tablet calendar"]).to include("535 Authentication Credentials Invalid")
    expect(trouble["Garden calendar"]).to eq("550 5.1.1 no such user")
  end
end
