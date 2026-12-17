require "rails_helper"

# The kitchen tablet's choices, made in the page: which recipes share a button,
# when the screen goes dark, which half a pinned recipe lands in, and what a
# timer tap sends with the connection down and back.
RSpec.describe "Kitchen tablet page" do
  let(:result) { JsRunner.output("spec/javascript/kitchen_runner.js") }

  describe "browsing recipes" do
    it "lists a handful straight off, by title" do
      expect(result["grouping"]["few"]).to eq([[nil, ["Deep Dish", "Tacos", "Waffles"]]])
    end

    it "puts more behind their tags, a recipe under each of its tags, untagged ones last" do
      expect(result["grouping"]["many"]).to eq([
        ["breakfast", ["Pancakes", "Waffles"]],
        ["Dessert", ["Brownies"]],
        ["dinner", ["Chili", "Deep Dish", "Tacos"]],
        ["Pizza", ["Deep Dish"]],
        ["Everything else", ["Lemonade"]],
      ])
    end
  end

  describe "soft-off" do
    let(:soft_off) { result["soft_off"] }

    it "goes dark after the quiet minutes, counting a running timer as someone there" do
      expect(soft_off).to eq(
        "touched_recently"   => false,
        "quiet_long_enough"  => true,
        "timer_just_cleared" => false,
        "never"              => false,
      )
    end
  end

  describe "pinned recipes" do
    let(:pins) { result["pins"] }

    it "fills the left half, then the right, then replaces the right" do
      expect(pins["first"]).to eq("left" => 1, "right" => nil)
      expect(pins["second"]).to eq("left" => 1, "right" => 2)
      expect(pins["third"]).to eq("left" => 1, "right" => 3)
    end

    it "leaves a tab that's already showing where it is" do
      expect(pins["tab_on_left"]).to eq("left" => 1, "right" => 3)
      expect(pins["tab_showing"]).to eq("left" => 1, "right" => 3)
    end

    it "keeps four, dropping the oldest one not on screen" do
      expect(pins["fifth_pins"]).to eq([1, 3, 4, 5])
      expect(pins["fifth_view"]).to eq("left" => 1, "right" => 5)
    end

    it "moves the other half over when one is unpinned and fills the gap from the tabs" do
      expect(pins["after_unpin"]).to eq("left" => 5, "right" => 3)
    end
  end

  describe "timers" do
    it "keeps counting a timer started offline, paused, with nothing sent" do
      expect(result["offline"]).to eq(
        "sent_while_offline" => 0,
        "waiting"            => ["start", "pause"],
        "running_here"       => [["Pizza", true]],
      )
    end

    it "sends the start then the pause in order once online, the pause on the server's id" do
      expect(result["online"]["sent"]).to eq([
        ["POST", "/familiar/timers"],
        ["POST", "/familiar/timers/900/pause"],
      ])
      expect(result["online"]["start"]).to include(
        "seconds"     => 900,
        "name"        => "Pizza",
        "temperature" => "425°",
        "for_user_id" => 2,
      )
      expect(result["online"]["start"].keys).to include("client_id", "started_at", "device")
      expect(result["online"]).to include("server_id" => 900, "waiting" => 0)
    end

    it "keeps a timer the server refuses running on the tablet" do
      expect(result["refused"]["owner"]).to eq("device")
    end

    it "sends nothing for a tablet-only timer, nor for a synced one stopped before it went" do
      expect(result["local"]["sent"].map(&:last)).not_to include("Rice", "Pasta")
      expect(result["local"]["left"]).to eq(["Rice"])
    end

    it "cancels on the server a timer stopped while its start was on the way" do
      expect(result["local"]["sent"]).to eq([
        ["POST", "/familiar/timers", "Eggs"],
        ["DELETE", "/familiar/timers/900", nil],
      ])
      expect(result["local"]["waiting"]).to eq(0)
    end
  end

  describe "a recipe sent from a phone" do
    it "opens the first time the tablet sees it, saying who sent it" do
      expect(result["sent"]["opened"]).to eq("id" => 9, "title" => "Curry", "sent_from" => "Chelsea")
    end

    it "doesn't open again when the same send comes back" do
      expect(result["sent"]["again"]).to be_nil
      expect(result["sent"]["taken"]).to eq(["a"])
    end

    it "remembers only the newest sends" do
      expect(result["sent"]["crowded"]).to eq(%w[y b])
    end
  end
end
