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

  it "keeps a change when storage is full, in the calendar's room and then in memory" do
    expect(result[:full_storage]).to eq(
      { made_room: ["Hello"], cache_gone: true, from_memory: ["Hello", "Dinner"], sent: 2, left: [] },
    )
  end

  it "keeps a change another open page made while this one was sending" do
    expect(result[:two_pages]).to eq(["Hello"])
  end

  it "holds on to a change answered with the login page" do
    expect(result[:signed_out]).to eq(["Hello"])
  end

  it "carries over the changes kept the old way, in order" do
    expect(result[:old_list]).to eq(["First", "Second"])
  end

  it "says so when an event made here has nothing left to save it" do
    expect(result[:lost]).to eq({ shown: ["Dinner"], dropped: ["Hello"] })
  end

  it "lets other events past one the server keeps failing on, and keeps that one's own in order", :aggregate_failures do
    stuck = result[:stuck_head]

    expect(stuck[:sent]).to eq(["PATCH /agenda_items/7", "PATCH /agenda_items/8"])
    expect(stuck[:left]).to eq(["/agenda_items/7", "/agenda_items/7/respond"])
    expect(stuck).to include(said: "Google said no", why: "trouble")
    expect(stuck[:then]).to eq(["PATCH /agenda_items/7", "POST /agenda_items/7/respond"])
    expect(stuck[:after]).to eq(0)
  end

  it "waits, and says why, when signed out or asked to slow down" do
    expect(result[:signed_out_401]).to eq({ left: ["Hello"], why: "signed_out", dropped: 0 })
    expect(result[:too_many]).to eq({ left: ["Hello"], why: "trouble", dropped: 0 })
  end

  it "counts the service worker's stand-in answer as being offline, not as the server failing" do
    expect(result[:offline_worker]).to eq({ why: "offline", attempts: 0 })
  end

  it "keeps a rename when the event is then dragged, and sends edits of different scopes apart" do
    expect(result.dig(:edit_then_drag, :together)).to eq(
      [{ scope: "occurrence", agenda_item: { name: "New name", start_at: 300, end_at: 400 } }],
    )
    expect(result.dig(:edit_then_drag, :apart)).to eq(["series", "occurrence", "series"])
  end

  it "shows the newer copy and says so when an event was changed somewhere else, and can put the change back" do
    expect(result[:changed_elsewhere]).to eq(
      shown: "Theirs",
      said:  ["changed somewhere else"],
      again: { shown: "Mine", body: [{ agenda_item: { name: "Mine" } }], dropped: 0 },
    )
  end

  it "keeps an event that was changed somewhere else when it was deleted here", :aggregate_failures do
    deleted = result[:deleted_changed]

    expect(deleted).to include(shown: "Theirs", said: ["changed somewhere else"])
    expect(deleted[:again]).to include(shown: nil, dropped: 0)
  end

  it "sends a refused event again with the invites that went with it" do
    expect(result[:try_again]).to eq(
      refused: 0,
      drawn:   "Dinner",
      sent:    ["POST /agenda_items", "POST /agenda_items/90/invitations"],
      dropped: 0,
    )
  end

  it "draws a date with no row of its own from its series again once a change to it is saved" do
    expect(result[:phantom_answer]).to eq(
      moved: ["p-44-2026-06-23", "p-44-2026-06-24"], kept: nil, after_ending: [],
    )
  end

  it "keeps one person's waiting changes for them while someone else is signed in", :aggregate_failures do
    person = result[:another_person]

    expect(person[:theirs]).to eq({ queue: [], shown: 0 })
    expect(person[:sent_as_them]).to eq(0)
    expect(person[:back]).to eq({ queue: ["Mine"], shown: ["Mine"] })
  end
end
