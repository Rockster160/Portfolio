# == Schema Information
#
# Table name: rituals
#
#  id          :bigint           not null, primary key
#  user_id     :bigint           not null
#  name        :string           not null
#  description :string
#  steps       :jsonb            not null
#  enabled     :boolean          default(TRUE), not null
#  run_count   :integer          default(0), not null
#  last_run_at :datetime
#  metadata    :jsonb            not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  position    :integer
#  tags        :text             default([]), not null, is an Array
#

require "rails_helper"

RSpec.describe Ritual do
  let(:user) { create(:user) }

  def build_ritual(steps, name: "Nightly")
    described_class.new(user: user, name: name, steps: steps)
  end

  def tell(message)
    described_class.step(:message_partner, { to: "someone", message: message })
  end

  # A ritual that can't run is worse than none at all: it fails at the exact
  # moment they were relying on it. So every step is checked when it's SAVED.
  describe "validation" do
    it "accepts steps whose talent and arguments both check out" do
      expect(build_ritual([tell("night")])).to be_valid
    end

    it "rejects a talent that doesn't exist" do
      ritual = build_ritual([{ "talent_name" => "launch_rocket", "payload" => {} }])

      expect(ritual).not_to be_valid
      expect(ritual.errors[:steps]).to be_present
    end

    it "rejects a step missing a required argument" do
      ritual = build_ritual([described_class.step(:message_partner, { to: "someone" })])

      expect(ritual).not_to be_valid
      expect(ritual.errors[:steps]).to be_present
    end

    it "rejects a talent that only means something once" do
      ritual = build_ritual([described_class.step(:dispel, {})])

      expect(ritual).not_to be_valid
      expect(ritual.errors[:steps]).to be_present
    end

    it "rejects an empty ritual" do
      expect(build_ritual([])).not_to be_valid
    end

    it "caps how long one can get" do
      expect(build_ritual(Array.new(described_class::MAX_STEPS + 1) { tell("hi") })).not_to be_valid
    end

    it "keeps two rituals from sharing a name, regardless of case" do
      described_class.create!(user: user, name: "Nightly", steps: [tell("night")])

      expect { described_class.create!(user: user, name: "nightly", steps: [tell("night")]) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "lets two PEOPLE each have a ritual by the same name" do
      described_class.create!(user: user, name: "Nightly", steps: [tell("night")])

      expect(described_class.new(user: create(:user), name: "Nightly", steps: [tell("night")])).to be_valid
    end
  end

  # A wait reads as a duration rather than as "set timer", and a repeated
  # step says how many times it runs, since that is half of what it does.
  describe "#summary" do
    it "names each talent by its most identifying argument", :aggregate_failures do
      [
        [:cast_sigil, { name: "Printer - Power On" }, "cast sigil: Printer - Power On"],
        [:set_timer, { seconds: 60, then_continue: true }, "wait 1 min"],
        [:set_timer, { seconds: 90 }, "set a 90 sec timer"],
        [:complete_chore, { chore: "8oz Water", count: 3 }, "complete chore: 8oz Water ×3"],
        [:complete_chore, { chore: "8oz Water", count: 1 }, "complete chore: 8oz Water"],
      ].each do |talent, payload, want|
        expect(build_ritual([described_class.step(talent, payload)]).summary).to eq([want]), talent.to_s
      end
    end
  end

  # What the Quick grid and the wall tablet both list. Starring used to be the
  # gate, which made saving a ritual two steps and left people looking at an
  # empty panel that told them to go star it somewhere they weren't.
  describe ".for_quick" do
    def ritual!(name, position: nil, enabled: true)
      described_class.create!(
        user: user, name: name, position: position, enabled: enabled, steps: [tell("hi")],
      )
    end

    it "puts the starred ones first in dragged order, then the rest by name" do
      ritual!("Zebra Starred", position: 1)
      ritual!("Apple Starred", position: 0)
      ritual!("Zebra")
      ritual!("Apple")

      expect(user.rituals.for_quick.pluck(:name)).to eq(["Apple Starred", "Zebra Starred", "Apple", "Zebra"])
    end

    it "leaves out the ones switched off" do
      ritual!("Off", enabled: false)

      expect(user.rituals.for_quick).to be_empty
    end
  end

  # A monitor key is what makes a kiosk button LIVE — the pad subscribes to it
  # and paints the broadcast `text`/`color` instead of the saved name. Every
  # ritual that hasn't opted in has to keep painting its name, so absence has
  # to read as nil rather than "".
  describe "#monitor" do
    it "reads the key out of metadata, and treats a missing or blank one as none", :aggregate_failures do
      ritual = build_ritual([tell("night")])
      expect(ritual.monitor).to be_nil

      ["", "   ", nil].each do |blank|
        ritual.metadata = { "monitor" => blank }
        expect(ritual.monitor).to be_nil
      end

      ritual.metadata = { "monitor" => "yoga-lights" }
      expect(ritual.monitor).to eq("yoga-lights")
      expect(ritual.serialize_for_client[:monitor]).to eq("yoga-lights")
    end
  end

  # A ritual tagged with a group sits on that group's chore hearth as a
  # tap-to-fire circle beside the chores.
  describe "hearth grouping" do
    def tagged!(name, *tags, **attrs)
      described_class.create!(user: user, name: name, tags: tags, steps: [tell(name)], **attrs)
    end

    it "matches any of its groups case-insensitively" do
      r = tagged!("Focus mode", "Work", "Home")

      expect(described_class.tagged("WORK")).to include(r)
      expect(described_class.tagged("home")).to include(r)
      expect(described_class.tagged(["Errands", "work"])).to include(r)
      expect(described_class.tagged("Errands")).not_to include(r)
    end

    it "lists its distinct groups, sorted by how they read" do
      tagged!("Focus mode", "Work")
      tagged!("Break mode", "Work")
      tagged!("Wind down", "home")

      expect(described_class.tag_names).to eq(["home", "Work"])
    end

    # The hearth's own set: enabled rituals of the group, pinned ones first.
    it "for_hearth takes the enabled rituals of the group, pinned first" do
      pinned   = tagged!("Focus mode", "Work", position: 0)
      unpinned = tagged!("Break mode", "Work")
      tagged!("Deep work", "Work", enabled: false)
      tagged!("Wind down", "Home")

      expect(described_class.for_hearth("Work")).to eq([pinned, unpinned])
    end

    it "draws as a stateless item - name, no occurrence fields" do
      item = tagged!("Focus mode", "Work").hearth_item

      expect(item[:kind]).to eq(:ritual)
      expect(item[:name]).to eq("Focus mode")
      expect(item[:short_name]).to eq("Focus mode")
      expect(item).not_to have_key(:progress_count)
      expect(item).not_to have_key(:target_count)
    end

    it "carries its groups in the client payload" do
      expect(tagged!("Focus mode", "Work", "Home").serialize_for_client[:tags]).to eq(["Work", "Home"])
    end
  end

  describe "#markers" do
    it "produces the shape ProposalBuilder takes, symbol keys and all" do
      ritual = build_ritual([tell("night")])

      expect(ritual.markers).to eq([{ talent_name: :message_partner, payload: { to: "someone", message: "night" } }])
    end

    it "drops a step whose talent has since been removed rather than blowing up mid-run" do
      ritual = build_ritual([tell("night")])
      ritual.save!
      ritual.update_column(:steps, [{ "talent_name" => "gone_now", "payload" => {} }])

      expect(ritual.reload.markers).to be_empty
    end
  end
end
