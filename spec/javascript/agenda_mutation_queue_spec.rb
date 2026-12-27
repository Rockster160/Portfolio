require "rails_helper"

# The calendar's save queue, run in node against a fake server: what a refused
# save leaves on the screen.
RSpec.describe "Agenda mutation queue (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/agenda_mutation_queue_runner.js", symbolize: true) }

  it "takes a new item the server refused off the screen, and says something didn't save" do
    expect(result[:refused_create]).to eq({ temp_left: false, ids: [], dropped: 1 })
  end

  it "swaps a saved new item for the server's copy" do
    expect(result[:saved_create]).to eq({ temp_left: false, ids: ["1612"], dropped: 0 })
  end

  it "leaves a refused edit on the screen for the person to undo" do
    expect(result[:refused_edit]).to eq({ kept: "Renamed here", dropped: 1 })
  end

  it "keeps an event made offline shared and tentative, and sends each change to its real id", :aggregate_failures do
    offline = result[:offline_invite]

    expect(offline[:offline]).to include(status: "tentative", attendees: ["Lisa"])
    expect(offline[:sent]).to eq(
      ["POST /agenda_items", "POST /agenda_items/90/invitations", "PATCH /agenda_items/90"],
    )
    expect(offline[:after]).to include(status: "tentative", attendees: ["Lisa"])
    expect(offline).to include(temp_left: false, dropped: 0)
    expect(offline[:late]).to all(end_with("/agenda_items/90/respond"))
  end

  it "shows a repeating event made offline, keeps it through a sync, and swaps in its real id", :aggregate_failures do
    series = result[:offline_series]
    drawn = ["p-new-2026-06-23", "p-new-2026-06-30", "p-new-2026-07-07"]

    expect(series[:offline]).to eq(drawn)
    expect(series[:after_sync]).to eq(drawn)
    expect(series[:saved]).to eq(["p-44-2026-06-23", "p-44-2026-06-30", "p-44-2026-07-07"])
    expect(series[:sent]).to eq(
      ["POST /agenda_schedules", "PATCH /agenda_items/p-44-2026-06-23/reminder"],
    )
    expect(series[:late]).to eq("p-44-2026-06-23")
  end

  it "drops the invites waiting on an event the server refused, along with it" do
    expect(result[:refused_with_invites]).to eq(
      { sent: ["POST /agenda_items"], left: 0, dropped: 1, ids: [] },
    )
  end

  it "puts an event back as it was when an invite is refused" do
    expect(result[:refused_invite]).to eq({ during: ["nobody"], after: [] })
  end

  it "keeps a change still on its way over the server's copy from before it" do
    expect(result[:server_copy]).to eq("tentative")
  end
end
