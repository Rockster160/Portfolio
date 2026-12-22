require "rails_helper"

# The quest board's rules run on the phone: what a count is, whether a quest is
# on the board, what a tap and a hold do. These drive the real module in node
# through the uses the board was built for.
RSpec.describe "the quest board rules (JS-side)" do
  let(:cases) { JsRunner.output("spec/javascript/quest_rules_runner.js", symbolize: true)[:cases] }

  it "takes the number in a quick add as the target and leaves {n} in the name" do
    expect(cases[:quick_add]).to eq(name: "Wish on {n} stars", target: 20)
    expect(cases[:quick_add_plain]).to eq(name: "Feed the cat", target: 1)
  end

  it "searches for an icon by the name's words, without its count" do
    expect(cases[:icon_query_n]).to eq("Collect stars")
    expect(cases[:icon_query_typed]).to eq("Wish on stars")
    expect(cases[:icon_query_plain]).to eq("Feed the cat")
  end

  it "counts the hours before the reset hour toward the previous day" do
    expect(cases[:game_day_before_reset]).to eq("2026-11-04")
    expect(cases[:game_day_after_reset]).to eq("2026-11-05")
  end

  describe "wishing on stars, then collecting them" do
    it "has nothing to collect when nothing was wished on" do
      expect(cases[:stars_none]).not_to include("collect")
    end

    it "collects as many as were wished on the night before, after-midnight wishes included" do
      expect(cases[:stars_wished]).to eq(16)
      expect(cases[:stars_next_day]).to eq(
        visible:      ["wish", "collect", "shovel", "rock", "mush"],
        target:       16,
        name:         "Collect 16 stars",
        wishes_reset: 0,
      )
    end

    it "doesn't count past the target" do
      expect(cases[:stars_capped]).to eq(count: 16, again: nil)
      expect(cases[:wish_19_done]).to be(false)
      expect(cases[:wish_20_done]).to be(true)
    end
  end

  describe "a shovel topped up by rocks" do
    let(:shovel) { cases[:shovel] }

    it "keeps its points across days while the rock starts each day at zero" do
      expect(shovel[:next_day]).to eq(17)
      expect(shovel[:rock_today]).to eq(0)
    end

    it "takes the rock's points back off the shovel when the rock is held" do
      expect(shovel[:after_rock_undo]).to eq(17)
      expect(shovel[:undone_hooks]).to eq(1)
      expect(shovel[:second_rock_undo]).to be_nil
    end

    it "undoes the shovel's own tap, and a reset, from the shovel" do
      expect(shovel[:after_shovel_undo]).to eq(16)
      expect(shovel[:after_reset]).to eq(0)
      expect(shovel[:after_reset_undo]).to eq(16)
    end

    it "hands the hook the count it reached" do
      expect(shovel[:hook]).to include(kind: "event", name: "Rock", notes: "rock 1", state: "pending")
      expect(shovel[:hook][:data]).to include(count: 1, action: "tap")
    end
  end

  describe "mushrooms, daily in November" do
    it "is only on the board in November, by the game day" do
      expect(cases[:mush_october]).to be(false)
      expect(cases[:mush_november]).to be(true)
      expect(cases[:mush_dec1_2am]).to be(true)
    end

    it "fires its completion invocation only on the tap that finishes it" do
      expect(cases[:mush_hooks]).to eq(first: 0, last: [["mushrooms_done", "complete"]])
    end

    it "starts over the next day" do
      expect(cases[:mush_tomorrow]).to eq(0)
    end
  end

  it "runs an open-ended evening window past midnight to the reset hour" do
    expect(cases[:window_evening]).to be(true)
    expect(cases[:window_after_midnight]).to be(true)
    expect(cases[:window_noon]).to be(false)
  end

  it "shows a quest only on its days of the week" do
    expect(cases[:days_weds]).to be(true)
    expect(cases[:days_thu]).to be(false)
  end

  it "shows a conditional quest once the quest it waits on is done" do
    expect(cases[:gated_before]).to be(false)
    expect(cases[:gated_after]).to be(true)
  end

  it "starts a weekly quest's week on Monday" do
    expect(cases[:weekly_wed]).to eq("w:2026-11-02")
    expect(cases[:weekly_sun]).to eq("w:2026-11-02")
    expect(cases[:weekly_mon]).to eq("w:2026-11-09")
  end

  it "prunes old days and taps but keeps a count that never resets" do
    expect(cases[:prune]).to eq(periods: ["all"], log: 0)
  end

  it "shows a count-down quest as what's left, stopping at empty" do
    expect(cases[:down_new]).to eq(100)
    expect(cases[:down_after_rock]).to eq(92)
    expect(cases[:down_empty]).to eq(shown: 0, done: true)
  end

  it "sets a count straight to a number, the shown one for a count-down quest" do
    expect(cases[:set_count]).to eq(shown: 90, hooks: 0, undone: 100, capped: 20, same: nil)
  end

  it "resets or sets another quest from an effect, and a hold puts it back" do
    expect(cases[:set_effects]).to eq(
      after_sell: { shovel: 100, tally: 3, changes: 3 },
      after_undo: { shovel: 70, tally: 0 },
      first_buy:  70,
      bought:     60,
      resold:     3,
      again:      1,
    )
  end

  describe "a batch quest: talk to every villager around, fifty days over" do
    let(:batch) { cases[:batch] }

    it "counts the talks done against the villagers around and can't be tapped" do
      expect(batch[:partway]).to eq(count: 2, target: 3, settle: 0)
      expect(batch[:tap_auto]).to be_nil
    end

    it "adds one to the fifty-day counter once, firing its hook as complete" do
      expect(batch[:doneDay]).to eq(done: true, fifty: 1)
      expect(batch[:fired]).to eq([[["talked_to_all", "complete"]]])
      expect(batch[:again]).to eq(0)
    end

    it "takes the day back when a talk under it is undone" do
      expect(batch[:reversed]).to eq(1)
      expect(batch[:after_undo]).to eq(0)
    end

    it "leaves out a villager who isn't around that day" do
      expect(batch[:thursday]).to eq(target: 2, done: true, fifty: 2)
      expect(batch[:nobody_visible]).to be(false)
    end

    it "takes any, and at least N" do
      expect(batch[:at_least]).to eq(count: 2, target: 2, done: true)
      expect(batch[:any]).to eq(target: 1, done: true)
    end
  end

  it "doesn't go round forever when batch quests read each other" do
    expect(cases[:batch_loop]).to eq(done: false, fired: 0)
  end

  describe "hidden quests" do
    let(:hidden) { cases[:hidden] }

    it "never shows a hidden quest on the board" do
      expect(hidden[:before]).to eq(["rock"])
      expect(hidden[:after]).to eq(["rock", "chest"])
      expect(hidden[:unhid]).to be(true)
    end

    it "still counts, finishes, fires and gates other quests while hidden" do
      expect(hidden[:gems]).to eq(3)
      expect(hidden[:key]).to be(true)
      expect(hidden[:fired]).to eq([["gems_found"]])
    end
  end

  it "keeps sections in the board's order, renaming and removing them with their quests" do
    expect(cases[:sections]).to eq(
      first: ["Visitors", "Dailies", "Old"],
      after: ["Dailies", "Villagers", "Long term"],
      items: ["Villagers", "Dailies", "", ""],
    )
  end

  it "leaves a locked quest alone when it's tapped, while effects and a typed count still move it" do
    expect(cases[:locked]).to eq(
      tapped:     nil,
      after_tap:  0,
      after_coin: 5,
      after_set:  12,
      locked:     true,
      coin:       false,
    )
  end
  describe "a quest that asks on the tap" do
    let(:turnips) { cases[:turnips] }

    it "asks for the price as a number" do
      expect(turnips[:asks]).to be(true)
      expect(turnips[:no_ask]).to be(false)
      expect(turnips[:fields]).to eq([{ label: "Price", type: "number", options: nil }])
    end

    it "logs the answer as blank notes, fills {Price} in written ones, and hands every hook the values" do
      expect(turnips[:entry]).to eq(Price: 104)
      expect(turnips[:hooks]).to eq([
        { notes: "104", values: { Price: 104 } },
        { notes: "AM 104 bells, tap 1", values: { Price: 104 } },
        { notes: "", values: { Price: 104 } },
      ])
    end

    it "leaves a quest that doesn't ask as it was" do
      expect(turnips[:plain]).to eq([{ notes: "", values: nil }])
    end

    it "reads selects, dates and repeated labels the way a chore's notes do" do
      expect(cases[:ask_parse][:fields]).to eq([
        { label: "Where", type: "select", options: ["Nook's Cranny", "Daisy, Mae"] },
        { label: "Day", type: "date", options: nil },
        { label: "Price", type: "number", options: nil },
      ])
      expect(cases[:ask_parse][:filled]).to eq("Sold at Daisy, Mae on 2026-11-29 for 98 (98)")
      expect(cases[:ask_parse].slice(:blank, :junk, :text)).to eq(blank: nil, junk: nil, text: "7")
    end
  end
  describe "perfect snowboys owing big snowflakes" do
    let(:snowboy) { cases[:snowboy] }

    it "owes one the day a perfect snowboy is built, and nothing before" do
      expect(snowboy[:before]).to eq(target: 0, visible: false)
      expect(snowboy[:built]).to eq(target: 1, visible: true)
    end

    it "stacks perfect snowboys from the last four days, one tap each" do
      expect(snowboy[:stacked]).to eq(target: 3, visible: true)
      expect(snowboy[:tapped]).to eq(count: 1, done: false)
      expect(snowboy[:all_tapped]).to be(true)
    end

    it "lets each one go after its fourth day" do
      expect(snowboy[:last_day]).to eq(target: 3, visible: true)
      expect(snowboy[:melting_day]).to eq(target: 1, visible: true)
      expect(snowboy[:gone]).to eq(target: 0, visible: false)
    end

    it "owes nothing for a snowboy that wasn't perfect, or one taken back" do
      expect(snowboy[:not_perfect]).to eq(0)
      expect(snowboy[:undone]).to eq(0)
    end

    it "matches the answer case aside, and never without one" do
      expect(snowboy[:answers]).to eq([true, false, true])
    end
  end

  describe "a quest ticked off on the server while the board is open" do
    let(:absorb) { cases[:absorb] }

    it "takes the tick into the board once, with its entry for an undo" do
      expect(absorb.slice(:taken, :again, :count, :log)).to eq(
        taken: true,
        again: false,
        count: 1,
        log:   ["eserver"],
      )
    end

    it "leaves a quest already done here, and one the board doesn't have" do
      expect(absorb.slice(:already_done, :already_log, :missing)).to eq(
        already_done: false,
        already_log:  0,
        missing:      false,
      )
    end
  end
end
