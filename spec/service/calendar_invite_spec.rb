require "rails_helper"

RSpec.describe CalendarInvite do
  let(:owner) { create(:user) }
  let(:lisa) { User.create!(email: "lisa@example.com", invitation_token: "abc-def") }
  let(:share) { create(:agenda, user: owner, name: "Lopez").agenda_shares.create!(user: lisa) }

  it "writes the welcome with the link that makes their account and the app's link" do
    AppDevice.save_install_url(:agenda, "https://testflight.apple.com/join/Cal123")

    mail = described_class.new(share).mail

    expect(mail[:subject]).to eq("#{owner.username} added you to the Lopez calendar")
    links = ["/calendar/join/abc-def", "https://testflight.apple.com/join/Cal123"]
    expect(mail[:body]).to include(*links)
  end

  it "gives someone with an account the calendar's address once" do
    steve = create(:user, email: "steve@example.com")
    body = described_class.new(share.agenda.agenda_shares.create!(user: steve)).mail[:body]

    expect(body.scan(%r{https?://[^\s"<]*/agenda}).uniq.size).to eq(1)
  end

  it "points to the App Store once the app is there, without TestFlight's steps", :aggregate_failures do
    AppDevice.save_install_url(:agenda, "https://apps.apple.com/app/agenda/id123")

    body = described_class.new(share).mail[:body]

    expect(body).to include("from the App Store: https://apps.apple.com/app/agenda/id123")
    expect(body).not_to include("TestFlight")
  end

  it "doesn't promise someone who can only look that they can add events" do
    share.update!(permission: :viewer)

    expect(described_class.new(share).mail[:body]).not_to include("You can add events")
  end

  it "leaves the app out until there's a link for it" do
    expect(described_class.new(share).mail[:body]).not_to include("TestFlight")
  end
end
