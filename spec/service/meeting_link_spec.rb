require "rails_helper"

# The link that joins a call, picked out of text full of other links.
RSpec.describe MeetingLink do
  it "finds a Teams call booked through Paradox's short link, and not its reschedule page" do
    notes = <<~TXT
      Reschedule: https://olivia.paradox.ai/r/abc123
      Click here to join the interview by Microsoft Teams: https://oli.vi/pIkb7WGj.
    TXT

    expect(described_class.in(notes)).to eq("https://oli.vi/pIkb7WGj")
  end

  it "finds nothing in text with no call link" do
    expect(described_class.in("Cancel at https://olivia.paradox.ai/c/abc123")).to be_nil
  end
end
