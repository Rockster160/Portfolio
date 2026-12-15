require "rails_helper"

RSpec.describe Spell, type: :model do
  # A prophecy that CronParse can't read resolves to next_cast_at: nil, which is
  # indistinguishable from a spell that has no schedule at all — it just never runs
  # again, silently. These are what stands in front of that.
  describe "prophecy validation" do
    let(:user) { create(:user) }

    def build_spell(prophecy)
      user.spells.build(name: "Subject", attunement: "incant:sub", code: "// noop", prophecy: prophecy)
    end

    it "accepts every prophecy form currently live in production" do
      [
        "1 * * * *",
        "0 7 * * *",
        "0 9 1 */2 *",
        "0 6 * * 1,3,5",
        "0 0 1 2,4,6,8,10,12 *",
        "0 7 * * 4 | 0 7 * * 0",
      ].each do |prophecy|
        expect(build_spell(prophecy)).to be_valid, "expected #{prophecy.inspect} to be accepted"
      end
    end

    it "accepts a blank prophecy" do
      expect(build_spell(nil)).to be_valid
      expect(build_spell("")).to be_valid
    end

    it "rejects a prophecy it cannot read" do
      spell = build_spell("not a prophecy")

      expect(spell).not_to be_valid
      expect(spell.errors[:prophecy]).to be_present
    end

    describe "against the user's own anchors" do
      before do
        user.anchors.create!(key: "sun:sunset")
        user.anchors.create!(key: "trash:pickup")
      end

      it "accepts an anchor the user has, with or without an offset" do
        ["sun:sunset", "sun:sunset-5m", "trash:pickup+1h30m", "sun:sunset-5m | 0 6 * * *"].each do |prophecy|
          expect(build_spell(prophecy)).to be_valid, "expected #{prophecy.inspect} to be accepted"
        end
      end

      # The point of the redesign: a user-created anchor validates without anyone
      # adding it to a list in Ruby.
      it "accepts an anchor created moments ago" do
        user.anchors.create!(key: "school:bell")

        expect(build_spell("school:bell-10m")).to be_valid
      end

      # An anchor that doesn't exist yet does NOT block the save. A spell written
      # before its feeder is a legitimate half-finished state, so it warns,
      # naming the missing anchor and the ones that do exist.
      it "saves against an anchor that doesn't exist yet, with a warning" do
        spell = build_spell("sun:sunet-5m")

        expect(spell.save).to be(true)
        expect(spell.prophecy_warnings.join).to include("sun:sunet", "sun:sunset", "trash:pickup")
        expect(build_spell("sun:sunset-5m").prophecy_warnings).to be_empty
      end

      it "warns once per missing anchor in a multi-anchor prophecy" do
        spell = build_spell("sun:sunset-5m | school:bell-1h | tide:high+2h")

        expect(spell).to be_valid
        expect(spell.prophecy_warnings.length).to eq(2)
        expect(spell.prophecy_warnings.join).to include("school:bell", "tide:high")
      end

      it "warns rather than blocking when another user owns the anchor" do
        create(:user).anchors.create!(key: "tide:high")
        spell = build_spell("tide:high-1h")

        expect(spell).to be_valid
        expect(spell.prophecy_warnings.join).to include("tide:high")
      end

      it "explains a malformed offset rather than calling the anchor unknown" do
        spell = build_spell("sun:sunset-5")

        expect(spell).not_to be_valid
        expect(spell.errors[:prophecy].join).to include("sun:sunset-5m")
      end

      # Unreadable is different from unsatisfied: no amount of setting things up
      # later makes "nonsense" a schedule, so that still blocks.
      it "still rejects a mix where one side is unreadable" do
        expect(build_spell("sun:sunset-5m | nonsense")).not_to be_valid
        expect(build_spell("sun:sunset-5m | sun:sunset-5")).not_to be_valid
      end
    end

    it "warns rather than blocking when the user has no anchors at all" do
      spell = build_spell("sun:sunset-5m")

      expect(spell).to be_valid
      expect(spell.prophecy_warnings.join).to include("sun:sunset")
    end

    it "has nothing to warn about for a plain prophecy" do
      expect(build_spell("0 6 * * *").prophecy_warnings).to be_empty
      expect(build_spell(nil).prophecy_warnings).to be_empty
    end

    # VowRunnerWorker finds spells by `pending` and Arcana::Casting stamps
    # last_cast_at afterwards. If that stamp could be blocked by an unreadable
    # prophecy on a legacy row, the spell would stay pending and re-run forever.
    it "lets a legacy row with an unreadable prophecy stamp last_cast_at, until the prophecy is edited" do
      spell = build_spell("0 6 * * *")
      spell.save!
      spell.update_columns(prophecy: "garbage that predates this validation")

      expect(spell.update(last_cast_at: Time.current)).to be(true)
      expect(spell.update(prophecy: "still garbage")).to be(false)
    end
  end

  describe "sigil args" do
    let(:user) { create(:user) }

    def build_spell(attunement)
      Spell.new(user: user, name: "T", attunement: attunement, code: "")
    end

    describe "#sigil?" do
      it "is true for a sigil attunement" do
        expect(build_spell("sigil()").sigil?).to eq(true)
        expect(build_spell("sigil(content([a:String]))::Hash").sigil?).to eq(true)
      end

      it "is false for any other attunement" do
        expect(build_spell("email:from:hunter").sigil?).to eq(false)
        expect(build_spell("monitor:laundry").sigil?).to eq(false)
        expect(build_spell(nil).sigil?).to eq(false)
        expect(build_spell("").sigil?).to eq(false)
      end
    end

    describe "#sigil_args_str" do
      it "returns the raw args string, verbatim, and nil when there are none", :aggregate_failures do
        {
          "email:from:hunter"                                                      => nil,
          nil                                                                      => nil,
          "sigil()"                                                                => nil,
          "sigil()::Hash"                                                          => nil,
          "sigil(name:String age:Numeric)"                                         => "name:String age:Numeric",
          "sigil(content([person:String deposit:Numeric note:Text]))"              =>
                                                                                      "content([person:String deposit:Numeric note:Text])",
          'sigil("Start Event ID" TAB Numeric BR "New Filament" TAB String)::Hash' =>
                                                                                      '"Start Event ID" TAB Numeric BR "New Filament" TAB String',
        }.each do |attunement, want|
          expect(build_spell(attunement).sigil_args_str).to eq(want), attunement.inspect
        end
      end
    end
  end

  describe "last cast log" do
    let(:user) { FactoryBot.create(:user, phone: "5559990401") }
    let(:spell) {
      described_class.create!(
        user: user, name: "Last Exec", attunement: "incant:lastexec", code: "// noop", enabled: true,
      )
    }

    def make_cast_log(started_at:, finished_at:)
      CastLog.create!(
        user: user, spell: spell, status: :success, auth_type: :invoke,
        started_at: started_at, finished_at: finished_at
      )
    end

    describe "#last_cast_log" do
      it "returns the most recently started finished cast log" do
        make_cast_log(started_at: 3.minutes.ago, finished_at: 3.minutes.ago + 1.second)
        newest = make_cast_log(started_at: 1.minute.ago, finished_at: 1.minute.ago + 1.second)

        expect(spell.last_cast_log).to eq(newest)
      end

      it "ignores cast logs that never finished" do
        finished = make_cast_log(started_at: 5.minutes.ago, finished_at: 4.minutes.ago)
        CastLog.create!(
          user: user, spell: spell, status: :started, auth_type: :invoke, started_at: 1.minute.ago,
        )

        expect(spell.last_cast_log).to eq(finished)
      end

      it "returns nil when the spell has never run" do
        expect(spell.last_cast_log).to be_nil
      end

      # Only (spell_id, started_at DESC) is indexed, so ordering on finished_at
      # sorts every cast log the spell ever logged to return one row.
      it "orders on the indexed column, not finished_at" do
        make_cast_log(started_at: 2.minutes.ago, finished_at: 1.minute.ago)
        order_clause = spell.cast_logs.finished.order(:started_at).reverse_order.limit(1).to_sql[/ORDER BY.*/]

        expect(order_clause).to include("started_at")
        expect(order_clause).not_to include("finished_at")
      end
    end

    describe "#execute" do
      it "adopts the cast log it just created, the newest after running twice" do
        first = spell.execute({}, auth: :cast, auth_id: user.id)
        expect(spell.last_cast_log).to be(first.cast_log)

        second = spell.execute({}, auth: :cast, auth_id: user.id)
        expect(spell.last_cast_log.id).to eq(second.cast_log.id)
      end

      it "reads counterspell off the run without another query" do
        casting = spell.execute({}, auth: :cast, auth_id: user.id)
        allow(spell.cast_logs).to receive(:finished).and_raise("should not re-query")

        expect { spell.counterspelled? }.not_to raise_error
        expect(casting.cast_log).to be_present
      end
    end
  end

  # What the editor is allowed to offer this person. `keep:` is what stops a
  # read-only shared spell from being unrenderable for the person it's shared
  # with — see the note on Arcana::Schema.
  describe ".schema" do
    let(:other) { create(:user) }

    it "gates the owner-only classes per user" do
      expect(described_class.schema(User.me)).to include("[Tesla]")
      expect(described_class.schema(other)).not_to include("[Tesla]")
    end

    it "still builds [Spellbook] from that person's own sigils" do
      described_class.create!(
        user: other, name: "Do Thing", attunement: "sigil(a:String)", code: "// noop", enabled: true,
      )

      expect(described_class.schema(other)).to include("#DoThing(a:String)")
    end

    it "passes kept classes through the gate" do
      expect(described_class.schema(other, keep: %w[Mac])).to include("[Mac]")
    end
  end

  describe "#used_classes" do
    def build_spell(code)
      described_class.new(user: create(:user), name: "T", attunement: "", code: code)
    end

    it "names the classes a spell calls" do
      spell = build_spell(<<~'ARCANA')
        active = Trip.active?()::Boolean
        nav = Tesla.navigate(stop)::Boolean
      ARCANA

      expect(spell.used_classes).to contain_exactly("Trip", "Tesla")
    end

    it "skips instance calls on variables" do
      expect(build_spell("len = stop.length()::Numeric").used_classes).to be_empty
    end

    it "reaches indented calls inside content blocks" do
      spell = build_spell(<<~'ARCANA')
        outer = Universal.if({
          inner = Tesla.stop()::Boolean
        })::Any
      ARCANA

      expect(spell.used_classes).to contain_exactly("Universal", "Tesla")
    end

    it "is empty for a spell with no code yet" do
      expect(build_spell(nil).used_classes).to eq([])
    end
  end
end
