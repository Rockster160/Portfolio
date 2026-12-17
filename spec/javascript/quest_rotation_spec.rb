require "rails_helper"

# A rotation quest runs on the phone: one daily pick, each option at most once
# a week, extras on top. These drive the real module in node.
RSpec.describe "the quest board rotation (JS-side)" do
  let(:cases) { JsRunner.output("spec/javascript/quest_rotation_runner.js", symbolize: true)[:cases] }

  it "runs the week Monday to Sunday" do
    expect(cases[:week].values_at(0, 6)).to eq(["2026-11-09", "2026-11-15"])
  end

  it "fills a fixed day without anything recorded" do
    expect(cases[:mains]).to eq(["b", "a", nil, nil, nil, "sat", "sun"])
  end

  it "marks due only a daily option missing from both this week and last" do
    expect(cases[:standings]).to include(
      a:   { picked: true, due: false },
      b:   { picked: true, due: false },
      c:   { picked: false, due: false },
      d:   { picked: false, due: true },
      sat: { picked: true, due: false },
      x:   { picked: false, due: false },
    )
  end

  it "lets a recorded pick take a fixed day's place" do
    expect(cases[:fixed_displaced][:main]).to eq("d")
    expect(cases[:fixed_displaced][:standings][:sat]).to eq(picked: false, due: false)
  end

  it "keeps an extra beside the day's pick and takes it back on a second tap" do
    expect(cases[:extra]).to eq(main: "sun", extras: ["x"])
    expect(cases[:extra_taken_back]).to eq([])
  end

  it "clears a pick tapped again" do
    expect(cases[:main_taken_back]).to be_nil
  end

  it "forgets old days and a deleted rotation's picks" do
    expect(cases[:pruned][:days]).not_to include("2026-08-01")
    expect(cases[:pruned][:rotations]).to eq(["visitors"])
  end

  describe "quests that only show while a visitor is in town" do
    let(:visitor) { cases[:visitor] }

    it "shows the visitor's quests only on the days it's here" do
      expect(visitor[:before]).to eq(["quiet"])
      expect(visitor[:wisp_day]).to eq(["spirits"])
      expect(visitor[:next_day]).to eq(["quiet", "after"])
    end

    it "counts a fixed day and an extra as being here" do
      expect(visitor[:saturday]).to eq(["quiet", "on_sat", "with_x"])
    end

    it "takes the quest back off when the pick is taken back" do
      expect(visitor[:wisp_taken_back]).to eq(["quiet"])
    end

    it "drops a condition whose visitor was removed, so the quest isn't stuck hidden" do
      expect(visitor[:removed][:spirits]).to eq([])
      expect(visitor[:removed][:on_sat]).to eq(1)
    end
  end

  describe "an option whose rules change how other quests count, like a daily fortune" do
    let(:fortune) { cases[:fortune] }

    it "lets an any-day rotation repeat a pick day after day, never marking one due" do
      expect(fortune[:two_days]).to eq(["bad", "bad"])
      expect(fortune[:standings]).to all(include(picked: false, due: false))
    end

    it "doubles what wears the shovel, from another quest's effect and its own tap, and undoes the doubled amount" do
      expect(fortune[:bad][:rock]).to eq([
        { item: "rock", period: "d:2026-11-10", delta: 1 },
        { item: "shovel", period: "all", delta: 2 },
      ])
      expect(fortune[:bad][:shovel_tap]).to eq(2)
      expect(fortune[:bad][:worn]).to eq(4)
      expect(fortune[:bad][:after_undo]).to eq(2)
    end

    it "stops the rules of a cancelled pick for that day, and a fresh pick starts uncancelled" do
      expect(fortune[:cancelled][:here]).to eq([{ id: "bad", cancelled: true }])
      expect(fortune[:cancelled][:factor]).to eq(1)
      expect(fortune[:picked_again]).to eq(2)
    end

    it "holds the shovel still: the rock counts and logs, the shovel doesn't move, and its own tap does nothing" do
      expect(fortune[:good]).to eq(rock: ["rock"], hooks: 1, shovel_tap: nil, worn: 0)
    end

    it "keeps a quest's hooks from firing without changing its count" do
      expect(fortune[:quiet]).to eq(hooks: 0, shovel: 1)
    end

    it "multiplies two rules on the same quest" do
      expect(fortune[:stacked]).to eq(6)
    end

    it "drops a rule whose quest was deleted" do
      expect(fortune[:dropped]).to eq([])
    end
  end

  describe "a quest that fills in a rotation, like Fortune filling in the day's fortune" do
    let(:fill) { cases[:fill] }

    it "counts the quest and records the option as today's pick, whose rules take effect" do
      expect(fill[:picked]).to eq(main: "good", extras: [])
      expect(fill[:done]).to be(true)
      expect(fill[:held]).to eq(0)
    end

    it "reads the option as an answer named for the rotation, which a blank event hook logs" do
      expect(fill[:entry][:answers]).to eq("Daily Fortune": "Belongings: good luck")
      expect(fill[:entry][:hook]).to eq("Belongings: good luck")
      expect(fill[:answer_effect]).to eq(1)
    end

    it "takes the pick back with the tap" do
      expect(fill[:undone]).to eq(picked: { main: nil, extras: [] }, done: false)
    end

    it "replaces an earlier pick, and puts it back on undo" do
      expect(fill[:replaced]).to eq(picked: { main: "good", extras: [] }, before: "bad", shovel: 0)
      expect(fill[:restored]).to eq(main: "bad", extras: [])
    end

    it "leaves a pick changed on the card since alone" do
      expect(fill[:changed_on_card]).to eq(main: "bad", extras: [])
    end

    it "adds an extra beside the pick without a second one taking it away, keeping what was asked" do
      expect(fill[:extra][:picked]).to eq(main: "bad", extras: ["lucky"])
      expect(fill[:extra][:answers]).to eq(Mood: "fine", "Daily Fortune": "Lucky charm")
      expect(fill[:extra][:logged]).to eq("fine")
      expect(fill[:extra][:again][:added]).to be(false)
      expect(fill[:extra_after_one_undo]).to eq(main: "bad", extras: ["lucky"])
      expect(fill[:extra_after_both]).to eq(main: "bad", extras: [])
    end

    it "does nothing for a quest that fills in nothing, or a rotation since deleted" do
      expect(fill[:plain_fill]).to be_nil
      expect(fill[:gone]).to eq(fills: nil, tap: nil)
    end

    it "offers the editor every rotation, and saves Nothing as no setting" do
      expect(fill[:choices]).to eq([["", "Nothing"], ["fortunes", "(unnamed rotation)"]])
      expect(fill[:read]).to eq([nil, "fortunes"])
    end
  end
end
