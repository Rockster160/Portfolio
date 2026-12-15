require "rails_helper"

# The conversation's actions live behind one header button and one popover: a
# root list, and a panel per choice that has its own options, swapping in place.
# "In place" is the part worth holding: separate popovers each with their own
# open/close pair fail by having two on screen at once.
RSpec.describe "Conversation actions menu" do
  let(:result) { JsRunner.output("spec/javascript/conversation_actions_menu_runner.js") }

  it "starts closed" do
    expect(result["closed_at_boot"]).to eq("open" => false, "panel" => nil, "expanded" => nil)
  end

  it "opens on the root list" do
    expect(result["opened"]).to eq("open" => true, "panel" => "root", "expanded" => "true")
  end

  describe "a choice that has its own options" do
    # The whole point of one popover instead of five. `showPanel` names the one
    # to show, so there is no arrangement of taps that leaves two up.
    it "replaces the list rather than opening beside it" do
      expect(result["into_suggest"]["panel"]).to eq("suggest")
      expect(result["into_suggest"]["root_hidden"]).to be(true)
      expect(result["into_suggest"]["open"]).to be(true)
    end

    it "goes back to the list" do
      expect(result["after_back"]["panel"]).to eq("root")
    end

    it "acts and closes when one of the options is picked" do
      expect(result["after_suggest"]["open"]).to be(false)
      expect(result["after_stash"]["open"]).to be(false)
      expect(result["after_mood"]["open"]).to be(false)
    end
  end

  it "acts and closes on a choice with no options of its own" do
    expect(result["after_affirmation"]["open"]).to be(false)
  end

  it "sends what was picked, not just which row was tapped" do
    expect(result["requests"]).to include(
      a_hash_including(
        "url"  => "/familiar/quick_action",
        "body" => { "kind" => "checkin", "mood" => "low", "conversation_id" => 42 },
      ),
      a_hash_including(
        "url"  => "/familiar/quick_action",
        "body" => { "kind" => "stash", "category" => "work", "conversation_id" => 42 },
      ),
    )
  end

  it "arms the composer for the stashed bucket" do
    expect(result["armed"]).to eq(["work"])
  end

  # Reopening onto whichever panel the last tap left showing hides the rest of
  # the list, and the only way out is a back row nobody expected to need.
  it "comes back to the root list on the next open" do
    expect(result["reopened"]["panel"]).to eq("root")
  end

  describe "closing" do
    it "closes on a tap outside" do
      expect(result["after_outside"]["open"]).to be(false)
      expect(result["after_outside"]["expanded"]).to eq("false")
    end

    it "stays open for a tap inside it" do
      expect(result["inside_stays_open"]).to eq(
        "open" => true, "panel" => "stash", "expanded" => "true",
      )
    end
  end

  # A claude/bash thread has nothing behind the button, and the menu it opens
  # is the pet's.
  describe "on a conversation that isn't Familiar's" do
    it "takes the button away and shuts the menu" do
      expect(result["non_familiar"]["toggle_hidden"]).to be(true)
      expect(result["non_familiar"]["open"]).to be(false)
    end

    it "gives it back on the way in" do
      expect(result["back_to_familiar"]["toggle_hidden"]).to be(false)
    end
  end

  # Saved rituals are the top of the root list, one tap away, rendered by the
  # server and re-read on each open.
  describe "the saved rituals" do
    # Server-rendered, so they are there on the first frame: at the top of the
    # root list, a loading line would push every row under it down on each open.
    it "is already in the list before any request answers" do
      expect(result["rows_at_boot"]).to eq([{ "id" => "5", "label" => "Wind down" }])
    end

    it "sits in the root list rather than a panel of its own" do
      expect(result["after_open"]["panel"]).to eq("root")
    end

    # The re-read is what the fetch is still for: one saved since this page
    # loaded shows up without a reload.
    it "picks up one saved since the page loaded" do
      expect(result["after_open"]["rows"]).to eq(
        [{ "id" => "5", "label" => "Wind down" }, { "id" => "9", "label" => "Cup water" }],
      )
    end

    it "runs the one tapped and closes" do
      expect(result["requests"]).to include(
        a_hash_including("url" => "/familiar/rituals/5/run", "method" => "POST"),
      )
      expect(result["after_ritual"]["open"]).to be(false)
    end

    # The rows are already correct, and a refresh nobody asked for failing is
    # no reason to take them away.
    it "leaves the rows standing when the re-read fails" do
      expect(result["after_failed_refresh"]["rows"]).to eq(
        [{ "id" => "5", "label" => "Wind down" }, { "id" => "9", "label" => "Cup water" }],
      )
    end

    # A redraw clears the rows it drew last time, or an emptied list would
    # still show the last ritual it had.
    it "clears the rows when there are none left" do
      expect(result["empty"]["rows"]).to eq(0)
    end
  end
end
