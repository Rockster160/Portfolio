require "rails_helper"

# The details modal is filled in by agenda.js (fillDetailsModal and the
# hydrate functions), which silently skips any hook it can't find. The modal
# layout writes into `content_for(:modals)`, so that is where it's read from.
RSpec.describe "agenda_items/_details_modal" do
  let(:page) {
    without_partial_double_verification {
      allow(view).to receive(:agenda_app?).and_return(false)
    }
    render(partial: "agenda_items/details_modal")
    Nokogiri::HTML.fragment(view.content_for(:modals))
  }

  it "has a row for those invited apart from the people still to invite", :aggregate_failures do
    invites = page.at_css("[data-invites-row]")

    expect(invites.at_css("[data-invites-heading]")).to be_present
    expect(invites.at_css("ul[data-invited-list]")).to be_present
    expect(invites.at_css("[data-invites-list]")).to be_present
    expect(invites.at_css("[data-invites-feedback]")).to be_present
  end

  it "notes what inviting does and what the guest list doesn't", :aggregate_failures do
    notes = page.css(".panel-info-tip").map { |tip| tip.text.strip }

    expect(notes).to include(a_string_including("notification"))
    expect(notes).to include(a_string_including("Nobody on it is contacted"))
  end

  it "gives every answer a word, no answer included" do
    labels = JSON.parse(page.at_css("[data-attendees-row]")["data-status-labels"])

    expect(labels).to eq(
      "needsAction" => "No answer yet",
      "accepted"    => "Going",
      "tentative"   => "Maybe",
      "declined"    => "Can't go",
    )
  end
end
