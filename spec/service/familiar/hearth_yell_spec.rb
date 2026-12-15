require "rails_helper"

RSpec.describe Familiar::HearthYell do
  # Its own copy: an example here moves them into a household, and User.me is
  # memoized for the whole process, so changing it would outlast the rollback.
  let(:user) { User.find(User.me.id) }
  let(:housemate) { FactoryBot.create(:user) }
  let!(:kitchen) { hearth!(user, "Kitchen") }
  let!(:office) { hearth!(user, "Office") }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def hearth!(owner, name, shared: false)
    meta = { "hearth" => true, "chore_tags" => ["Chores"] }
    meta["shared"] = true if shared
    owner.conversations.create!(mode: :familiar, name: name, last_message_at: Time.current, metadata: meta)
  end

  def yell!(hearth: "Kitchen", key: "dinner", body: "🍕 Dinner's ready", **opts)
    described_class.yell!(user: user, hearth: hearth, key: key, body: body, **opts)
  end

  describe ".yell!" do
    it "yells on the hearth it names, case aside, with a leading emoji as the icon" do
      expect(yell!(hearth: "kitchen")).to eq([kitchen])

      yells = described_class.wire(kitchen.reload)
      expect(yells.size).to eq(1)
      expect(yells.first).to include("key" => "dinner", "body" => "Dinner's ready", "icon" => "🍕")
      expect(described_class.wire(office.reload)).to be_empty
    end

    it "yells nowhere with no hearth named, or one that doesn't exist" do
      expect(yell!(hearth: nil)).to be_empty
      expect(yell!(hearth: "Garage")).to be_empty
      expect(described_class.wire(kitchen.reload)).to be_empty
      expect(described_class.wire(office.reload)).to be_empty
    end

    it "yells on every hearth whose pet has the name when no hearth does" do
      kitchen.update!(familiar_theme: :moss)
      expect(yell!(hearth: "moss")).to eq([kitchen])

      office.update!(familiar_theme: :moss)
      expect(yell!(hearth: "Moss", key: "lunch")).to contain_exactly(kitchen, office)
    end

    it "takes the pet's hearth said the way a person says it" do
      kitchen.update!(familiar_theme: :moss)

      expect(yell!(hearth: "Moss's hearth")).to eq([kitchen])
      expect(yell!(hearth: "moss’s Hearth", key: "lunch")).to eq([kitchen])
    end

    it "takes the hearth so named over the hearths a pet of that name is on" do
      kitchen.update!(familiar_theme: :moss)
      moss = hearth!(user, "Moss")

      expect(yell!(hearth: "Moss")).to eq([moss])
    end

    it "yells on every hearth for all" do
      expect(yell!(hearth: "all")).to contain_exactly(kitchen, office)
    end

    it "reaches a hearth a housemate shared, and tells everyone who can see it" do
      house = ChoreHousehold.create!(name: "Home", owner_user: housemate)
      housemate.update!(chore_household_id: house.id)
      user.update!(chore_household_id: house.id)
      porch = hearth!(housemate, "Porch", shared: true)
      hearth!(housemate, "Private")

      expect(yell!(hearth: "porch")).to eq([porch])
      expect(yell!(hearth: "private")).to be_empty
      sent = hash_including(data: hash_including(kind: :hearth_yells, conversation_id: porch.id))
      expect(MonitorChannel).to have_received(:broadcast_to).with(housemate, sent)
      expect(MonitorChannel).to have_received(:broadcast_to).with(user, sent)
    end

    it "keeps a sound as the notes it plays, and drops a bare name" do
      yell!(sound: [[400, 392, 0.9, "sine"], [200, 0, 0, nil]])
      yell!(key: "other", sound: "alarm")

      sounds = described_class.yells(kitchen.reload).transform_values { |y| y["sound"] }
      expect(sounds).to eq("dinner" => [[400, 392.0, 0.9, "sine"], [200, 0, 0, nil]], "other" => nil)
    end

    it "repeats its sound only when asked, and only when it has one" do
      yell!(sound: [[400, 392, 0.9, "sine"]], repeat: true)
      yell!(key: "once", sound: [[400, 392, 0.9, "sine"]])
      yell!(key: "quiet", repeat: true)

      repeats = described_class.yells(kitchen.reload).transform_values { |y| y["repeat"] }
      expect(repeats).to eq("dinner" => true, "once" => nil, "quiet" => nil)
    end

    it "replaces the words under a standing key rather than adding a second" do
      yell!(body: "Dinner in 5")
      yell!(body: "Dinner's ready")

      expect(described_class.wire(kitchen.reload).pluck("body")).to eq(["Dinner's ready"])
    end

    it "stops on its own once its minutes run out, but not a newer telling" do
      allow(FamiliarHearthYellExpireWorker).to receive(:perform_at)
      freeze_time {
        yell!(minutes: 10)
        expected = [10.minutes.from_now, kitchen.id, "dinner", Time.current.iso8601(3)]
        expect(FamiliarHearthYellExpireWorker).to have_received(:perform_at).with(*expected)
      }
      first = described_class.yells(kitchen.reload)["dinner"]["raised_at"]

      travel 1.minute
      yell!(minutes: 10)
      FamiliarHearthYellExpireWorker.new.perform(kitchen.id, "dinner", first)
      expect(described_class.yells(kitchen.reload)).to have_key("dinner")

      travel 11.minutes
      expect(described_class.wire(kitchen.reload)).to be_empty
      second = kitchen.metadata["yells"]["dinner"]["raised_at"]
      FamiliarHearthYellExpireWorker.new.perform(kitchen.id, "dinner", second)
      expect(kitchen.reload.metadata).not_to have_key("yells")
    end
  end

  describe ".resolve!" do
    it "stops the yell under the key on every hearth, and leaves others standing" do
      yell!(hearth: "all")
      yell!(hearth: "Office", key: "mail", body: "📬 Mail's here")

      expect(described_class.resolve!(user: user, key: "dinner")).to contain_exactly(kitchen, office)
      expect(described_class.wire(kitchen.reload)).to be_empty
      expect(described_class.wire(office.reload).pluck("key")).to eq(["mail"])
      expect(described_class.resolve!(user: user, key: "dinner")).to be_empty
    end
  end

  describe "a tap on the pet" do
    it "stops every yell on that hearth" do
      yell!(hearth: "all")

      Familiar::Pat.call(kitchen)

      expect(described_class.wire(kitchen.reload)).to be_empty
      expect(described_class.wire(office.reload)).not_to be_empty
    end
  end

  # Familiar::HearthSound turns what a spell hands over into notes the browser's
  # beeps can play: [milliseconds, hertz, volume, wave].
  describe "the notes a sound plays" do
    it "keeps playable notes, reins in the rest, and plays nothing from a name" do
      notes = ->(sound) { Familiar::HearthSound.notes(sound) }
      wild  = [[60_000, 90_000, 4, "kazoo"], [-5, 440, 1, "sine"]]

      expect(notes.call([[400, 392, 0.9, "Sine"], [200, 0, 0, nil]])).to eq(
        [[400, 392.0, 0.9, "sine"], [200, 0, 0, nil]],
      )
      expect(notes.call(wild)).to eq([[10_000, 20_000.0, 1.0, "sine"]])
      expect(notes.call([300, 440, 0.5, "square"])).to eq([[300, 440.0, 0.5, "square"]])
      expect(notes.call("nap")).to eq([])
      expect(notes.call(nil)).to eq([])
    end
  end
end
