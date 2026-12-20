require "rails_helper"

RSpec.describe Arcana::Casting do
  describe "executing" do
    include ActiveJob::TestHelper

    let(:execute) { described_class.call(user, code, input_data) }
    let(:user) { User.me }
    let(:code) { "" }
    let(:input_data) { {} }
    let(:ctx) { execute.ctx }

    describe "[Universal]" do
      context "if" do
        # let(:code) { arcana_fixture(:garage_cell) }
        let(:code) {
          <<-ARCANA
            z71ef = Universal.if({
              na887 = Boolean.new(true)::Boolean
            }, {
              tbd36 = Universal.print("Success")::String
            }, {
              f6187 = Universal.print("Failure")::String
            })::Any
          ARCANA
        }

        it "sets the values of the variables inside the block and stores the print output" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :Boolean, value: true },
            tbd36: { class: :String,  value: "Success" },
            z71ef: { class: :Any,     value: "Success" },
          })
          expect(ctx[:output]).to eq(["Success"])
        end
      end
    end

    describe "[Boolean]" do
      context "if" do
        # let(:code) { arcana_fixture(:garage_cell) }
        let(:code) {
          <<-ARCANA
            na887 = Boolean.new(true)::Boolean
            na882 = Boolean.new(false)::Boolean
            tbd36 = Universal.print("\#{na882}")::String
            # abc123 = Universal.print("\#{na882}")::String # Doesn't show up in vars
          ARCANA
        }

        it "sets the values of the variables inside the block and stores the print output" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :Boolean, value: true },
            na882: { class: :Boolean, value: false },
            tbd36: { class: :String,  value: "false" },
          })
          expect(ctx[:output]).to eq(["false"])
        end
      end
    end

    describe "Btn Receiver" do
      let!(:receiver) {
        Spell.create(
          name:       "Btn Receiver",
          attunement: "websocket:receive",
          code:       receiver_code,
          user:       User.me,
        )
      }
      let(:receiver_code) {
        <<-ARCANA
          input = Universal.input_data()::Hash
          channel = input.get("channel_id")::String
          btn = input.get("btn_id")::String
          u1fad = Universal.print("\#{input}")::String
          data = Hash.new({
            ycd2a = Keyval.new("rgb", "0,40,150")::Keyval
            b2075 = Keyval.new("for_ms", "1500")::Keyval
            wa198 = Keyval.new("flash", "")::Keyval
          })::Hash
          l008c = Universal.print("\#{channel}:\#{btn}")::String
          r5e2a = Universal.if({
            ke292 = Boolean.eq(channel, "desk")::Boolean
          }, {
            mba58 = Universal.if({
              sb48d = btn.match("busp")::Boolean
            }, {
              v6e62 = ActionEvent.add("Auvelity")::ActionEvent
              f7e22 = Universal.exit()::Any
            }, {})::Any
            fcb22 = Universal.if({
              vada9 = btn.match("water")::Boolean
            }, {
              gb704 = ActionEvent.add("Water")::ActionEvent
              k8447 = Universal.exit()::Any
            }, {})::Any
            feef9 = Universal.if({
              i0011 = btn.match("soda")::Boolean
            }, {
              s8ff0 = ActionEvent.create({
                jd135 = ActionEventData.name("Soda")::ActionEventData
                n2a70 = ActionEventData.notes("Mountain Dew")::ActionEventData
              })::ActionEvent
              la9b8 = Universal.exit()::Any
            }, {})::Any
            u91d6 = Universal.if({
              pb4c1 = btn.match("protein")::Boolean
            }, {
              ocsstart = Hash.keyval("ocs", "start")::Hash
              cb42d = Universal.vow("ocs", ocsstart)::Numeric
              p05dd = Universal.exit()::Any
            }, {})::Any
          }, {})::Any
          cc1e7 = Universal.if({
            pfb53 = btn.match("teeth")::Boolean
          }, {
            d4425 = ActionEvent.add("Teeth")::ActionEvent
            f1630 = Universal.exit()::Any
          }, {})::Any
          gfe60 = Universal.if({
            p1a39 = btn.match("laundry")::Boolean
          }, {
            ycdd3 = Hash.keyval("laundry", "start")::Hash
            f2d3e = Universal.vow("laundry", ycdd3)::Numeric
            o822f = Universal.exit()::Any
          }, {})::Any
          k6b27 = Universal.if({
            e0d6d = btn.match("pullups")::Boolean
          }, {
            o4481 = ActionEvent.add("Handstand")::ActionEvent
            i746d = Universal.exit()::Any
          }, {})::Any
        ARCANA
      }

      describe "with an irrelevant invocation" do
        let(:invoke_data) {
          {
            channel:          "SocketChannel",
            user_id:          1,
            channel_id:       "garage",
            state:            "closed",
            connection_state: "receive",
            match_list:       [],
            named_captures:   {},
          }
        }

        it "casts the spell but has no side effects" do
          exe = receiver.execute(invoke_data)

          expect(ActionEvent.count).to eq(0)
          expect(exe.ctx.dig(:vars, :k6b27)).to be_present
          expect(exe.input_data[:channel]).to eq("SocketChannel")
          expect(exe.input_data[:channel_id]).to eq("garage")
        end
      end

      describe "with a relevant invocation" do
        let(:invoke_data) {
          {
            channel:          "SocketChannel",
            user_id:          1,
            channel_id:       "teeth",
            btn_id:           "teeth",
            connection_state: "receive",
            match_list:       [],
            named_captures:   {},
          }
        }

        it "casts the second spell and completes" do
          exe = receiver.execute(invoke_data)

          expect(ActionEvent.count).to eq(1)
          expect(ActionEvent.first.name).to eq("Teeth")
          expect(exe.ctx.dig(:vars, :k6b27)).not_to be_present
          expect(exe.input_data[:channel]).to eq("SocketChannel")
          expect(exe.input_data[:channel_id]).to eq("teeth")
        end
      end
    end

    describe "Duration" do
      let!(:sigil) {
        Spell.create(
          name:       "Duration",
          attunement: 'sigil("From" Date?:Start "To" Date:End "Figs" Numeric(1):SigFigs)::String',
          code:       sigil_code,
          user:       User.me,
        )
      }
      let(:sigil_code) {
        <<-ARCANA
          now = Date.now()::Numeric
          ge783 = Universal.params()::Array
          tbdab = ge783.splat({
            maybeStart = Keyword.Item()::Any
            end = Keyword.Item()::Numeric
            sigfigs = Keyword.Item()::Numeric
          })::Array
          start = Boolean.or(maybeStart, now)::Numeric
          l92c9 = Numeric.op(end, "-", start)::Numeric
          diff = l92c9.abs()::Numeric
          j5f2e = Hash.new({
            j3107 = Keyval.new("w", "604800")::Keyval
            gea82 = Keyval.new("d", "86400")::Keyval
            wbcc4 = Keyval.new("h", "3600")::Keyval
            d75ca = Keyval.new("m", "60")::Keyval
            i9522 = Keyval.new("s", "1")::Keyval
          })::Hash
          left = Universal.set!("left", diff)::Numeric
          lengths = Universal.set!("lengths", "")::String
          q7ed4 = j5f2e.each({
            time = Keyword.Key()::String
            seconds = Keyword.Value()::Numeric
            r64d9 = Universal.print("\#{time}=\#{seconds}")::String
            nf9ca = lengths.split(" ")::Array
            v70fb = nf9ca.length()::Numeric
            vd626 = Universal.if({
              aad68 = Boolean.compare(v70fb, ">=", sigfigs)::Boolean
              me715 = Boolean.compare(seconds, ">=", left)::Boolean
              zb2d1 = Boolean.or(aad68, me715)::Boolean
            }, {
              g08da = Universal.print("NEXT \#{time} \#{v70fb} >= \#{sigfigs} OR \#{seconds} >= \#{left}")::String
              k4a68 = Keyword.Next("")::None
            }, {
              e2268 = Universal.print("ELSE \#{time} \#{v70fb} >= \#{sigfigs} OR \#{seconds} >= \#{left}")::String
            })::Any
            x6f9b = Numeric.op(left, "/", seconds)::Numeric
            count = x6f9b.floor()::Numeric
            less = Numeric.op(count, "*", seconds)::Numeric
            h3d90 = left.op!("-=", less)::Numeric
            w3875 = Universal.set!("lengths", "\#{lengths} \#{count}\#{time}")::Any
          })::Hash
          g5c18 = Boolean.or(lengths, "0")::String
          j23d8 = g5c18.format("squish")::String
          ia9d7 = Universal.return(j23d8)::String
        ARCANA
      }
      let(:code) {
        <<-ARCANA
          time = String.new("#{Time.zone.local(2024, 7, 22, 9, 19, 17)}")::Date
          dur = Spellbook.Duration("", time, 1)::String
          abc = Universal.return(dur)::String
        ARCANA
      }

      it "returns the duration" do
        travel_to(Time.zone.local(2024, 7, 22, 8, 43, 34)) do
          exe = execute
          val = exe.ctx[:return_val]
          expect(val).to eq("35m")
        end
      end
    end
  end

  describe "auth" do
    let(:user) { FactoryBot.create(:user, phone: "5559990010") }
    let(:code) {
      <<~ARCANA
        out = Universal.print("hello")::String
      ARCANA
    }

    describe "auth_type / auth_type_id / invoked_scope" do
      it "stores auth and invoked_scope passed to .call, blank when not provided" do
        described_class.call(user, code, {})
        expect(CastLog.last).to have_attributes(auth_type: nil, auth_type_id: nil, invoked_scope: nil)

        described_class.call(
          user, code, {},
          auth: :cast, auth_id: user.id, invoked_scope: :ui_run
        )
        expect(CastLog.last).to have_attributes(auth_type: "cast", auth_type_id: user.id, invoked_scope: "ui_run")
      end

      # Every cast in one transaction used to share the transaction's start, so
      # each run's time took in everything that ran before it.
      it "times each run from its own start, not the transaction's" do
        ActiveRecord::Base.transaction do
          described_class.call(user, code, {})
          sleep(0.05)
          described_class.call(user, code, {})
        end

        first, second = CastLog.order(:id).last(2)
        expect(second.started_at).to be > first.finished_at
        expect(second.finished_at - second.started_at).to be < 0.05
      end

      it "auto-derives invoked_scope from the attuned scope" do
        spell = user.spells.create!(name: "myscope spell", attunement: "myscope", code: code, enabled: true)

        described_class.invoke(user, :myscope, {})

        cast_log = spell.reload.cast_logs.order(:id).last
        expect(cast_log).to be_present
        expect(cast_log.auth_type).to eq("invoke")
        expect(cast_log.invoked_scope).to eq("myscope")
      end

      it "carries auth_id from Arcana.invoke to CastLog row" do
        spell = user.spells.create!(name: "scoped spell", attunement: "scoped", code: code, enabled: true)

        Arcana.invoke(user, :scoped, {}, auth: :invoke, auth_id: 42_424_242)

        cast_log = spell.reload.cast_logs.order(:id).last
        expect(cast_log).to be_present
        expect(cast_log.auth_type).to eq("invoke")
        expect(cast_log.auth_type_id).to eq(42_424_242)
        expect(cast_log.invoked_scope).to eq("scoped")
      end

      it "tags prophecy-fired cast logs with auth_type=prophecy via Spell#execute" do
        spell = user.spells.create!(name: "prophecy spell", attunement: "cronnish", code: code, enabled: true)

        spell.execute(auth: :prophecy)

        cast_log = spell.reload.cast_logs.order(:id).last
        expect(cast_log.auth_type).to eq("prophecy")
        expect(cast_log.auth_type_id).to be_nil
      end
    end

    describe "auth_record / auth_label" do
      it "resolves the source record where there is a class for it, and labels every shape" do
        source_spell = user.spells.create!(name: "src", attunement: "src_lis", code: code, enabled: true)
        [
          [{ auth_type: :invoke, auth_type_id: source_spell.id }, source_spell, "Spell##{source_spell.id}"],
          [{ auth_type: :userpass, auth_type_id: user.id }, user, "User##{user.id}"],
          [{ auth_type: :prophecy }, nil, "prophecy"],
          [{ auth_type: :prophecy, auth_type_id: 5 }, nil, "prophecy#5"],
          [{ auth_type: :words }, nil, "words"],
          [{}, nil, "unknown"],
        ].each { |attrs, record, label|
          cast_log = CastLog.create!(user: user, **attrs)
          expect(cast_log.auth_record).to eq(record), attrs.inspect
          expect(cast_log.auth_label).to eq(label), attrs.inspect
        }
      end
    end
  end

  describe "payloads" do
    let(:user) { FactoryBot.create(:user, phone: "5559990002") }
    let(:code) {
      <<~ARCANA
        out = Universal.print("hello")::String
      ARCANA
    }

    it "writes code/input_data/ctx to CastLogPayload, not directly on CastLog" do
      expect { described_class.call(user, code, { foo: "bar" }) }.to change(CastLogPayload, :count).by(1)

      cast_log = CastLog.last
      expect(cast_log.payload_id).to be_present
      expect(cast_log.code).to eq(code)
      expect(cast_log.input_data).to include("foo" => "bar")
      expect(cast_log.ctx).to include("output" => ["hello"])
      expect(cast_log.output).to eq(["hello"])
      expect(cast_log.error).to be_nil
    end

    it "does not run inline compaction on initialize" do
      11.times { described_class.call(user, code, {}) }

      expect(CastLogPayload.count).to eq(11)
      expect(CastLog.where.not(payload_id: nil).count).to eq(11)
    end

    # A var can hold a large blob (a camera frame as base64). `store_progress`
    # writes `ctx.except(:vars)` and `broadcast!` sends named keys only, so
    # neither the payload nor the per-line broadcast carries a var's value.
    it "keeps var values out of the stored payload and off the socket" do
      big = "x" * 200_000
      allow_any_instance_of(Arcana::Runes::Universal).to receive(:request).and_return(
        code: 200, body: { "frame" => big },
      )
      broadcasts = []
      allow(SpellsChannel).to receive(:send_to) { |_u, _uuid, data| broadcasts << data }

      described_class.call(user, <<~'ARCANA', {})
        res = Universal.request("GET", "http://example.test", {}, {})::Hash
        huge = res.get("frame")::String
        out = Universal.return("done")::String
      ARCANA

      payload = CastLog.last.payload
      expect(payload.code.bytesize).to be < 1_000
      expect(payload.ctx.to_json).not_to include(big)
      expect(broadcasts.map(&:to_json).join).not_to include(big)
    end
  end

  # External Run-button POSTs arrive as string-keyed hashes after Sidekiq's JSON
  # roundtrip; Universal.sigilParams binders look up dig(:params).
  describe "external run input data" do
    let(:user) { User.me }

    let(:code) {
      <<~'ARCANA'
        params = Universal.sigilParams({
          color = Keyword.Item()::String
        })::Array
        out = Universal.return(color)::String
      ARCANA
    }

    it "binds positional args from a string- or symbol-keyed input_data hash" do
      expect(described_class.call(user, code, { "params" => ["White"], "Color" => "White" }).result).to eq("White")
      expect(described_class.call(user, code, { params: ["Blue"] }).result).to eq("Blue")
    end

    it "binds NamedArg lookups from a string-keyed input_data hash" do
      named_code = <<~'ARCANA'
        params = Universal.sigilParams({
          person = Keyword.NamedArg("person")::String
        })::Array
        out = Universal.return(person)::String
      ARCANA
      exe = described_class.call(user, named_code, { "person" => "Alice", "params" => ["Alice"] })
      expect(exe.result).to eq("Alice")
    end

    # Record invocations (event:add, agenda_item, chore_completion) hand the
    # casting an AR record, which has no `with_indifferent_access`.
    it "accepts an ApplicationRecord as input_data (Castable invocation path)" do
      event = ActionEvent.create!(user: user, name: "Whisper", notes: "Nap")
      record_code = <<~'ARCANA'
        evt = Universal.input_data()::ActionEvent
        act = evt.notes()::String
        out = Universal.return(act)::String
      ARCANA
      exe = described_class.call(user, record_code, event.with_arcana_attrs(action: :added))
      expect(exe.result).to eq("Nap")
    ensure
      event&.destroy
    end
  end

  describe "editor progress broadcasts" do
    let(:user) { User.me }
    let(:code) {
      <<~ARCANA
        a = String.new("one")::String
        b = String.new("two")::String
        c = String.new("three")::String
      ARCANA
    }
    let(:lines_sent) { [] }

    def run_with(subscribers)
      allow(::SpellsChannel).to receive(:send_to) { |_, _, data|
        lines_sent << data[:line]
        subscribers
      }
      described_class.call(user, code, {})
    end

    it "follows every line while the spell is open somewhere" do
      run_with(1)

      expect(lines_sent).to include(:a, :b, :c)
    end

    it "sends only the opening and the result when nobody is watching" do
      casting = run_with(0)

      expect(lines_sent.size).to eq(2)
      expect(casting.ctx[:vars].keys).to eq([:a, :b, :c])
    end
  end

  describe "failures" do
    let(:user) { create(:user) }

    def run(code, spell: nil)
      described_class.call(user, code, {}, spell: spell)
    end

    describe "a monitor refresh from inside a spell" do
      it "takes its content block and refreshes once the run ends", :aggregate_failures do
        calls = []
        allow(described_class).to(receive(:run_invocation).and_wrap_original { |orig, usr, scope, data, **kw|
          next (calls << data) && [] if scope.to_s == "monitor"

          orig.call(usr, scope, data, **kw)
        })

        exe = run(
          <<~ARCANA,
            a = Universal.invoke("monitor", {
              b = Keyval.new("monitor", "upcoming")::Keyval
            })::Vow
          ARCANA
        )

        expect(exe.cast_log.reload.status).to eq("success")
        expect(calls.map { |data| data.to_h.with_indifferent_access[:monitor] }).to eq(["upcoming"])
      end
    end

    describe "stopping from inside a block" do
      it "ends quietly even when the line holding it casts to something else", :aggregate_failures do
        exe = run(
          <<~ARCANA,
            a = Universal.try({
              b = nothere.get("x")::Any
            }, {
              c = Universal.exit()::Any
            })::Hash
            d = Universal.print("after")::String
          ARCANA
        )

        expect(exe.cast_log.reload.status).to eq("success")
        expect(exe.ctx[:output]).to be_empty
      end
    end

    describe "reporting an error and carrying on" do
      let(:spell) { create(:spell, user: user, name: "Guesses") }

      it "sends the caught error itself, from the line that raised, and runs the rest", :aggregate_failures do
        exe = run(
          <<~ARCANA,
            a = Universal.try({
              b = nothere.get("x")::Any
            }, {
              c = Universal.reportError("Asking for the estimate")::Boolean
            })::Any
            d = Universal.print("after")::String
          ARCANA
          spell: spell,
        )

        report = ErrorReport.sole
        expect(exe.cast_log.reload.status).to eq("success")
        expect(exe.ctx[:output]).to eq(["after"])
        expect(report).to have_attributes(section: "arcana:spell:#{spell.id}", tag: "spell", error_class: "Arcana::CastError")
        expect(report.message).to include("reported an error", "Asking for the estimate")
        expect(report.extra).to include("cast_log_id" => exe.cast_log.id, "line" => "b")
      end

      it "takes its text as the error outside a catch", :aggregate_failures do
        exe = run(
          <<~ARCANA,
            a = Universal.reportError("No estimate came back")::Boolean
            b = Universal.print("after")::String
          ARCANA
          spell: spell,
        )

        expect(exe.cast_log.reload.status).to eq("success")
        expect(exe.ctx[:output]).to eq(["after"])
        expect(ErrorReport.sole.message).to include("No estimate came back")
      end

      it "has nothing to send outside a catch with no text" do
        exe = run("a = Universal.reportError()::Boolean", spell: spell)

        expect(exe.cast_log.reload.status).to eq("failed")
      end

      it "sends nothing for a try that never raised" do
        run(
          <<~ARCANA,
            a = Universal.try({
              b = Universal.print("fine")::String
            }, {
              c = Universal.reportError()::Boolean
            })::Any
          ARCANA
          spell: spell,
        )

        expect(ErrorReport.count).to eq(0)
      end
    end

    describe "a spell that raises" do
      it "is a row on the errors page, grouped by its spell", :aggregate_failures do
        spell = create(:spell, user: user, name: "Breaks")
        exe = run("a = nothere.get(\"x\")::Any", spell: spell)

        report = ErrorReport.sole
        expect(exe.cast_log.reload.status).to eq("failed")
        expect(report).to have_attributes(section: "arcana:spell:#{spell.id}", tag: "spell", user_id: user.id)
        expect(report.extra).to include("cast_log_id" => exe.cast_log.id, "line" => "a")
      end
    end
  end

  describe "refresh coalescing" do
    # A spell that refreshes the same monitor view several times — the shape of a nap
    # press, which makes and releases a run of vows and each one recomputes the
    # Upcoming agenda — should recompute that view ONCE, at the end of the chain,
    # rather than once per refresh.
    describe "monitor refresh coalescing" do
      let(:user) { User.me }

      # Count the real dispatches (run_invocation is the inner method the coalescing
      # wrapper defers), and stand in for the monitor dispatch so no live monitor
      # spell actually runs. Other scopes are still invoked for real.
      def count_monitor_dispatch
        calls = []
        allow(described_class).to(
          receive(:run_invocation).and_wrap_original { |orig, usr, scope, data, **kw|
            next (calls << scope) && [] if scope.to_s == "monitor"

            orig.call(usr, scope, data, **kw)
          },
        )
        yield
        calls.length
      end

      it "fires one dispatch per distinct coalesced channel" do
        code = <<~ARCANA
          a = Monitor.refresh("upcoming", "")::Monitor
          b = Monitor.refresh("agenda", "")::Monitor
          c = Monitor.refresh("upcoming", "")::Monitor
        ARCANA
        expect(count_monitor_dispatch { described_class.call(user, code) }).to eq(2)
      end

      it "broadcasts a live status feed immediately instead of coalescing it" do
        # whisper-durations is exempt: each refresh dispatches inline (3), while the
        # repeated Upcoming recompute still collapses to one — 4 in total.
        code = <<~ARCANA
          a = Monitor.refresh("whisper-durations", "")::Monitor
          b = Monitor.refresh("upcoming", "")::Monitor
          c = Monitor.refresh("whisper-durations", "")::Monitor
          d = Monitor.refresh("upcoming", "")::Monitor
          e = Monitor.refresh("whisper-durations", "")::Monitor
        ARCANA
        expect(count_monitor_dispatch { described_class.call(user, code) }).to eq(4)
      end

      it "still dispatches when a refresh happens outside any cast" do
        # No coalescing unit active here, so it runs inline immediately.
        allow(described_class).to receive(:run_invocation).and_return([])
        expect(Arcana::RefreshCoalescer.active?).to be(false)
        described_class.invoke(user, :monitor, { channel: "upcoming" })
        expect(described_class).to have_received(:run_invocation).once
      end
    end
  end
end
