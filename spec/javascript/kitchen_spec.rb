require "rails_helper"

# The kitchen tablet's choices, made in the page: the order of the recipe tabs
# and their pins, when the screen goes dark, and what a timer tap sends with
# the connection down and back.
RSpec.describe "Kitchen tablet page" do
  let(:result) { JsRunner.output("spec/javascript/kitchen_runner.js") }

  describe "recipe tabs" do
    let(:tabs) { result["tabs"] }

    it "keeps the kitchen's order, pinned ones first in the order they were pinned" do
      expect(tabs["none"]).to eq(["Waffles", "brownies", "Chili", "Tacos"])
      expect(tabs["pinned"]).to eq(["Tacos", "Waffles", "brownies", "Chili"])
      expect(tabs["unpinned"]).to eq(["Waffles", "brownies", "Chili", "Tacos"])
    end

    it "puts dragged tabs in their new order in the places they held, leaving the rest put" do
      expect(tabs["reordered"]).to eq([4, 2, 3, 1, 5])
      expect(tabs["newcomer"]).to eq([3, 2, 1, 9])
    end

    it "gives each pin a color no other pin has, reusing one an unpin freed" do
      expect(tabs["colors"]).to eq(["red", "blue"])
      expect(tabs["refilled"]).to eq([[1, "blue"], [3, "red"]])
    end

    it "shows the picked recipe while it's a tab, else the first tab" do
      expect(tabs.values_at("shown_kept", "shown_gone", "shown_none")).to eq([3, 4, nil])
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

  describe "going to sleep" do
    let(:slept) { result["sleep"] }

    it "unpins every recipe pinned by hand" do
      expect(slept["by_hand"]).to eq([])
    end

    it "keeps a sent recipe pinned until the tablet has been used since it came" do
      expect(slept["sent_unused"]).to eq([3])
      expect(slept["sent_used"]).to eq([])
      expect(slept["sent_color"]).to eq("green")
    end

    it "holds a recipe sent while it was already pinned" do
      expect(slept["resent_pinned"]).to eq([2])
    end

    it "changes nothing on a touch when no pin is held" do
      expect(slept["nothing_held"]).to be(true)
    end
  end

  describe "a pinned recipe's timer" do
    it "drops its start circle while the timer it started runs, and brings it back once stopped" do
      expect(result["pinned"]).to eq(
        "before"    => ["pinned:7:0", "pinned:7:1"],
        "unrelated" => ["pinned:7:0", "pinned:7:1"],
        "running"   => ["pinned:7:1"],
        "stopped"   => ["pinned:7:0", "pinned:7:1"],
      )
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

  describe "a sheet's backdrop" do
    it "stays open when a drag from a field lets go past the sheet, and closes on a tap" do
      expect(result["backdrop"]).to eq(
        "dragged_out"   => 0,
        "tapped"        => 1,
        "tapped_inside" => 1,
      )
    end
  end

  describe "the Menu tab" do
    let(:menu) { result["menu"] }

    it "deals the next roll that isn't the meal already shown, and none once the deck is used up" do
      expect(menu["skips_shown"]).to eq(2)
      expect(menu["used_up"]).to be_nil
    end

    it "uses the tablet's own energy only on the day it was picked" do
      expect(menu["energy_keys"]).to eq(["unset", "2"])
      expect(menu.values_at("override", "stale", "unset")).to eq([3, 1, nil])
    end

    it "has nothing to roll when the one plate the menu offers is already shown, or none fits" do
      expect(menu["stays_put"]).to eq([true, false, false, true])
    end

    it "shows a dealt meal still waiting to be saved over the server's plan" do
      expect(menu["shown"]).to eq([
        ["lunch", 3, []],
        ["dinner", 2, ["Salmon"]],
        ["breakfast", nil, []],
      ])
    end
  end

  describe "a timer a Familiar started for the kitchen" do
    it "joins once, sends no start, and doesn't come back after it's stopped here" do
      expect(result["adopt"]["adopted"]).to eq([["Pasta", 700]])
      expect(result["adopt"]["sent"]).to eq([["DELETE", "/familiar/timers/700"]])
      expect(result["adopt"]["after"]).to eq(0)
    end
  end
end
