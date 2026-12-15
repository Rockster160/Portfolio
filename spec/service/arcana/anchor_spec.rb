require "rails_helper"

RSpec.describe "Arcana: Anchor", type: :service do
  # Anchors exist so a prophecy or vow can hang off a moving time WITHOUT anyone editing
  # Ruby. That only holds if a spell can create and feed one, which is what
  # these cover.
  describe "methods" do
    let(:user) { create(:user) }
    let(:tz) { ActiveSupport::TimeZone[user.timezone] }
    let(:tonight) { tz.local(2026, 8, 19, 20, 24) }

    # Every date in here is written out in full, so the wall clock is pinned:
    # `next_cast_at` answers with the next occurrence STILL AHEAD.
    noon = ActiveSupport::TimeZone["America/Denver"].local(2026, 8, 19, 12, 0)

    around { |example| travel_to(noon) { example.run } }

    def run(code)
      ::Arcana.cast(user, code).tap { |result|
        expect(result.ctx[:error]).to be_nil, "Arcana error: #{result.ctx[:error].inspect}"
      }
    end

    it "creates the anchor on first write" do
      run(<<~'ARCANA')
        at = Date.new(2026, 8, 19, 20, 24)::Date
        a = Anchor.set("sun:sunset", at, "2026-08-19")::Anchor
        out = Universal.return(a)::Hash
      ARCANA

      anchor = Anchor.for(user, "sun:sunset")
      expect(anchor).to be_present
      expect(anchor.occurrences.sole.occurs_at).to be_within(1.second).of(tonight)
      expect(anchor.occurrences.sole.identifier).to eq("2026-08-19")
    end

    it "makes a brand new key usable in a prophecy immediately" do
      run(<<~'ARCANA')
        at = Date.new(2026, 8, 20, 7, 0)::Date
        a = Anchor.set("trash:pickup", at, "2026-08-20")::Anchor
        out = Universal.return(a)::Hash
      ARCANA

      spell = user.spells.create!(
        name: "Bins", attunement: "incant:bins", code: "// noop", enabled: true,
        prophecy: "trash:pickup-30m",
      )

      expect(spell).to be_valid
      expect(spell.next_cast_at).to be_within(1.second).of(tz.local(2026, 8, 20, 6, 30))
    end

    it "replaces the occurrence when the same identifier is written again" do
      ["20, 24", "20, 34"].each do |clock|
        run(<<~ARCANA)
          at = Date.new(2026, 8, 19, #{clock})::Date
          a = Anchor.set("sun:sunset", at, "2026-08-19")::Anchor
          out = Universal.return(a)::Hash
        ARCANA
      end

      anchor = Anchor.for(user, "sun:sunset")
      expect(anchor.occurrences.count).to eq(1)
      expect(anchor.occurrences.sole.occurs_at).to be_within(1.second).of(tonight + 10.minutes)
    end

    it "appends when no identifier is given" do
      [19, 20].each do |day|
        run(<<~ARCANA)
          at = Date.new(2026, 8, #{day}, 20, 24)::Date
          a = Anchor.set("sun:sunset", at)::Anchor
          out = Universal.return(a)::Hash
        ARCANA
      end

      expect(Anchor.for(user, "sun:sunset").occurrences.count).to eq(2)
    end

    it "removes one occurrence and keeps the anchor" do
      anchor = user.anchors.create!(key: "sun:sunset")
      anchor.set_occurrence(tonight, identifier: "keep")
      anchor.set_occurrence(tonight + 1.day, identifier: "drop")

      run(<<~'ARCANA')
        gone = Anchor.remove("sun:sunset", "drop")::Boolean
        out = Universal.return(gone)::Boolean
      ARCANA

      expect(anchor.occurrences.reload.pluck(:identifier)).to eq(["keep"])
      expect(Anchor.for(user, "sun:sunset")).to be_present
    end

    it "clears every occurrence but leaves the anchor valid for a prophecy" do
      anchor = user.anchors.create!(key: "sun:sunset")
      anchor.set_occurrence(tonight, identifier: "a")

      run(<<~'ARCANA')
        done = Anchor.clear("sun:sunset")::Boolean
        out = Universal.return(done)::Boolean
      ARCANA

      expect(anchor.occurrences.reload).to be_empty
      expect(Anchor.for(user, "sun:sunset")).to be_present
    end

    it "answers what a prophecy of the same string would" do
      user.anchors.create!(key: "sun:sunset").set_occurrence(tonight, identifier: "a")

      result = run(<<~'ARCANA')
        at = Anchor.next("sun:sunset-5m")::Date
        out = Universal.return(at)::Date
      ARCANA

      expect(Time.parse(result.ctx[:return_val].to_s)).to be_within(1.second).of(tonight - 5.minutes)
    end

    it "re-resolves a dependent spell as a side effect of the write" do
      user.anchors.create!(key: "sun:sunset").set_occurrence(tonight, identifier: "2026-08-19")
      spell = user.spells.create!(
        name: "Porch", attunement: "incant:porch", code: "// noop", enabled: true,
        prophecy: "sun:sunset-5m",
      )

      run(<<~'ARCANA')
        at = Date.new(2026, 8, 19, 20, 42)::Date
        a = Anchor.set("sun:sunset", at, "2026-08-19")::Anchor
        out = Universal.return(a)::Hash
      ARCANA

      expect(spell.reload.next_cast_at).to be_within(1.second).of(tonight + 13.minutes)
    end

    it "won't create an anchor from a key that isn't domain:event" do
      run(<<~'ARCANA')
        at = Date.new(2026, 8, 19, 20, 24)::Date
        a = Anchor.set("sunset", at)::Anchor
        out = Universal.return(a)::Hash
      ARCANA

      expect(user.anchors.reload).to be_empty
    end
  end

  # An anchored vow is only worth anything if it actually RUNS. These go all
  # the way through: vow it from Arcana, let VowRunnerWorker pick it up the way
  # it does in production, and assert the attuned spell was cast.
  describe "anchored vows" do
    let(:user) { create(:user) }
    let(:tz) { ActiveSupport::TimeZone[user.timezone] }
    let(:tonight) { tz.local(2026, 8, 19, 20, 24) }

    let!(:anchor) {
      user.anchors.create!(key: "sun:sunset").tap { |a|
        a.set_occurrence(tonight, identifier: "2026-08-19")
        a.set_occurrence(tonight + 1.day - 1.minute, identifier: "2026-08-20")
      }
    }

    # The spell attuned to the scope the vow invokes.
    let!(:attuned_spell) {
      user.spells.create!(
        name: "Porch Lights", attunement: "porch_lights", enabled: true,
        code: <<~'ARCANA'
          d = Universal.input_data()::Hash
          room = d.get("room")::String
          out = Universal.print("lights on #{room}")::String
        ARCANA
      )
    }

    def make_vow(expression="sun:sunset-5m", name="porch-lights")
      result = ::Arcana.cast(user, <<~ARCANA)
        s = Anchor.vow("#{expression}", "#{name}", "porch_lights", {})::Vow
        out = Universal.return(s)::Hash
      ARCANA
      expect(result.ctx[:error]).to be_nil, "Arcana error: #{result.ctx[:error].inspect}"
      result
    end

    before { allow(Arcana::Vows).to receive(:add_job) } # no real sidekiq

    describe "vowing" do
      it "makes a vow bound to the occurrence it resolved" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow }

        vow = user.vows.reload.sole
        expect(vow.invoke).to eq("porch_lights")
        expect(vow.execute_at).to be_within(1.second).of(tonight - 5.minutes)
        expect(vow.anchor_occurrence.identifier).to eq("2026-08-19")
        expect(vow.offset_seconds).to eq(-300)
      end

      it "updates rather than stacking when vowed again, keeping separate names apart" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) do
          3.times { make_vow }
          expect(user.vows.reload.count).to eq(1)

          make_vow("sun:sunset-1h", "close-blinds")
        end

        expect(user.vows.reload.count).to eq(2)
      end

      it "can pin one specific occurrence" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow("sun:sunset[2026-08-20]-5m") }

        expect(user.vows.sole.anchor_occurrence.identifier).to eq("2026-08-20")
      end

      # A vow made in the past would fire the instant it exists, which
      # reads as "the reminder arrived at the event".
      it "refuses to vow something already gone by" do
        travel_to(tz.local(2026, 8, 19, 23, 0)) { make_vow("sun:sunset[2026-08-19]-5m") }

        expect(user.vows.count).to eq(0)
      end

      it "does nothing for an anchor that doesn't exist" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow("moon:rise-5m") }

        expect(user.vows.count).to eq(0)
      end
    end

    describe "when the anchor moves" do
      it "carries the pending vow with it" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) do
          make_vow
          anchor.set_occurrence(tonight + 18.minutes, identifier: "2026-08-19")
        end

        expect(user.vows.sole.execute_at).to(
          be_within(1.second).of(tonight + 13.minutes),
        )
      end

      # Created into the past it would be refused; moved into the past it's the
      # same vow firing the instant it lands, so it goes the same way.
      it "removes a vow the move puts in the past" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow }

        travel_to(tz.local(2026, 8, 19, 20, 10)) {
          anchor.set_occurrence(tonight - 30.minutes, identifier: "2026-08-19")
        }

        expect(user.vows.count).to eq(0)
      end
    end

    describe "re-arming a vow that has already fired" do
      it "un-fires the row, so it can come due again" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow }
        user.vows.sole.update!(started_at: tonight, completed_at: tonight)

        travel_to(tz.local(2026, 8, 19, 20, 22)) do
          anchor.set_occurrence(tonight + 40.minutes, identifier: "2026-08-19")
          make_vow("sun:sunset[2026-08-19]-5m")
        end

        vow = user.vows.sole
        expect(vow.execute_at).to be_within(1.second).of(tonight + 35.minutes)
        expect(vow.started_at).to be_nil
        expect(vow.completed_at).to be_nil
      end
    end

    describe "release" do
      it "removes the vowed row" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) do
          make_vow
          ::Arcana.cast(user, <<~ARCANA)
            gone = Anchor.release("sun:sunset-5m", "porch-lights")::Boolean
            out = Universal.return(gone)::Boolean
          ARCANA
        end

        expect(user.vows.count).to eq(0)
      end
    end

    # The part that actually matters: does it RUN.
    describe "casting" do
      def run_worker
        VowRunnerWorker.new.perform(user.id)
      end

      it "casts the attuned spell once its moment arrives, and only once" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) { make_vow }

        travel_to(tonight - 20.minutes) { run_worker }
        expect(attuned_spell.cast_logs.count).to eq(0)
        expect(user.vows.reload.sole).not_to be_started

        travel_to(tonight - 5.minutes + 1.second) do
          run_worker
          run_worker
        end
        expect(attuned_spell.cast_logs.count).to eq(1)
        expect(user.vows.reload.sole).to be_completed
      end

      it "hands the vow's data to the spell" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) do
          result = ::Arcana.cast(user, <<~ARCANA)
            d = Hash.new({
              k = Hash.keyval("room", "porch")::Keyval
            })::Hash
            s = Anchor.vow("sun:sunset-5m", "porch-lights", "porch_lights", d)::Vow
            out = Universal.return(s)::Hash
          ARCANA
          expect(result.ctx[:error]).to be_nil
        end

        travel_to(tonight - 5.minutes + 1.second) { run_worker }

        expect(attuned_spell.cast_logs.last.ctx["output"].to_s).to include("lights on porch")
      end

      # A move that lands the vow later must not let the old time fire it.
      it "fires at the moved time, not the original" do
        travel_to(tz.local(2026, 8, 19, 12, 0)) do
          make_vow
          anchor.set_occurrence(tonight + 30.minutes, identifier: "2026-08-19")
        end

        travel_to(tonight - 5.minutes + 1.second) { run_worker }
        expect(attuned_spell.cast_logs.count).to eq(0)

        travel_to(tonight + 25.minutes + 1.second) { run_worker }
        expect(attuned_spell.cast_logs.count).to eq(1)
      end
    end
  end
end
