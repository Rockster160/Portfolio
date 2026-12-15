require "rails_helper"

RSpec.describe Arcana::Runes::Universal do
  describe "universal" do
    include ActiveJob::TestHelper

    let(:execute) { ::Arcana.cast(user, code, input_data) }
    let(:user) { User.me }
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          rb9ed = String.new("Hello, World!")::String
          ydfcd = Boolean.new(false)::Boolean
          xfaed = Numeric.new(47)::Numeric
        })::Array
      ARCANA
    }
    let(:input_data) { {} }
    let(:ctx) { execute.ctx }

    # [Universal]
    #   #input_data::Hash
    #   #return(Any?)
    #   #if("IF" content "DO" content "ELSE" content)::Any
    #   #get(String)::Any // Variable reference
    #   #set!(String "=" Any)::Any
    #   #Crystal.read(String:"Crystal" Any)::Any
    #   #Crystal.dig(String:"Crystal" content(Keyval [Keyval.new]))::Any
    #   #Crystal.write(String:"Crystal" Any "=" Any)::Any
    #   #print(Text)::String
    #   #comment(Text)::None
    #   #command(String)::String
    #   #request("Method" String BR "URL" String BR "Params" Hash BR "Headers" Hash)::Hash
    #   #broadcast_websocket("Channel" TAB String BR "Data" TAB Hash)::Numeric
    #   #invoke(String Hash)::Numeric
    #   #dowhile(content(["Break"::Any "Next"::Any "Index"::Numeric]))::Any
    #   #loop(content(["Break"::Any "Next"::Any "Index"::Numeric]))::Any
    #   #times(Numeric content(["Break"::Any "Next"::Any "Index"::Numeric]))::Numeric

    # times

    describe "#loop, Next, Break, Index, Return" do
      # dowhile(enum_content)::Numeric
      let(:code) {
        <<-'ARCANA'
          outer_counter = Numeric.new(0)::Numeric
          inner_counter = Numeric.new(0)::Numeric
          fc4d9 = Universal.loop({
            oidx = Keyword.Index()::Numeric
            mb88e = Universal.print("Outer #{oidx}")::String
            nc692 = outer_counter.op!("+=", 1)::Numeric
            g2c6d = Universal.loop({
              iidx = Keyword.Index()::Numeric
              e1b14 = inner_counter.op!("+=", 1)::Numeric
              uc906 = Universal.if({
                v26d7 = iidx.even?()::Boolean
              }, {
                l9380 = Keyword.Next("")::Any
              }, {})::Any
              ub716 = Universal.print("Post Next #{iidx}")::String
              j52aa = Universal.if({
                q83c5 = Boolean.eq("#{iidx}", "3")::Boolean
              }, {
                e03a2 = Keyword.Break("")::Any
              }, {})::Any
              ub717 = Universal.print("Inner #{iidx}")::String
            })::Numeric
            pfe1b = Universal.set!("inner_counter", "0")::Numeric
            i5ad2 = Universal.if({
              q22df = Boolean.eq("#{outer_counter}", "3")::Boolean
            }, {
              m690b = Keyword.Break("")::Any
            }, {})::Any
          })::Numeric
        ARCANA
      }

      it "loops through, respecting breaks and nexts and return" do
        expect_successful_arcana
        expect(ctx.dig(:vars, :outer_counter, :value)).to eq(3)
        expect(ctx.dig(:vars, :inner_counter, :value)).to eq("0")
        expect(ctx[:output]).to eq([
          "Outer 0",
          "Post Next 1",
          "Inner 1",
          "Post Next 3",
          "Outer 1",
          "Post Next 1",
          "Inner 1",
          "Post Next 3",
          "Outer 2",
          "Post Next 1",
          "Inner 1",
          "Post Next 3",
        ])
      end
    end

    describe "#case" do
      let(:code) {
        <<-'ARCANA'
          val = String.new("banana")::String
          result = Universal.case(val, {
            a1234 = Keyword.When("apple", {
              b1234 = Universal.print("it's an apple")::String
            })::Any
            c1234 = Keyword.When("banana", {
              d1234 = Universal.print("it's a banana")::String
            })::Any
            e1234 = Keyword.When("cherry", {
              f1234 = Universal.print("it's a cherry")::String
            })::Any
          })::Any
        ARCANA
      }

      it "matches the correct branch" do
        expect_successful_arcana
        expect(ctx[:output]).to eq(["it's a banana"])
        expect(ctx.dig(:vars, :result, :value)).to eq("it's a banana")
      end
    end

    describe "#case with no match" do
      let(:code) {
        <<-'ARCANA'
          val = String.new("grape")::String
          result = Universal.case(val, {
            a1234 = Keyword.When("apple", {
              b1234 = Universal.print("it's an apple")::String
            })::Any
            c1234 = Keyword.When("banana", {
              d1234 = Universal.print("it's a banana")::String
            })::Any
          })::Any
        ARCANA
      }

      it "returns nil when no branch matches" do
        expect_successful_arcana
        expect(ctx[:output]).to eq([])
        expect(ctx.dig(:vars, :result, :value)).to be_nil
      end
    end

    describe "#case with else" do
      let(:code) {
        <<-'ARCANA'
          val = String.new("grape")::String
          result = Universal.case(val, {
            a1234 = Keyword.When("apple", {
              b1234 = Universal.print("it's an apple")::String
            })::Any
            c1234 = Keyword.When("else", {
              d1234 = Universal.print("no match")::String
            })::Any
          })::Any
        ARCANA
      }

      it "falls through to else" do
        expect_successful_arcana
        expect(ctx[:output]).to eq(["no match"])
      end
    end

    describe "#case with regex" do
      let(:code) {
        <<-'ARCANA'
          val = String.new("backyard")::String
          result = Universal.case(val, {
            a1234 = Keyword.When("/front/", {
              b1234 = Universal.print("front match")::String
            })::Any
            c1234 = Keyword.When("/back/", {
              d1234 = Universal.print("back match")::String
            })::Any
            e1234 = Keyword.When("else", {
              f1234 = Universal.print("no match")::String
            })::Any
          })::Any
        ARCANA
      }

      it "matches using regex" do
        expect_successful_arcana
        expect(ctx[:output]).to eq(["back match"])
      end
    end

    context "crystals and variables" do
      let(:code) {
        <<-ARCANA
          s1e23 = Universal.set!("abc", "123")::Numeric
          cf84b = Crystal.read("arcana", "answer")::Numeric
          w9886 = cf84b.op!("+=", 5)::Numeric
          ucf39 = s1e23.op!("+=", 5)::Numeric
          je119 = Crystal.read("arcana", "answer")::Numeric
          h43d4 = Universal.get("abc")::Numeric
          ga973 = Crystal.write("arcana", "answer", "4321")::Numeric
          d6c8b = ga973.op!("+=", 5)::Numeric
          b2a68 = Crystal.read("arcana", "answer")::Numeric
          q5fa3 = b2a68.op!("+=", 5)::Numeric
          t0f98 = Crystal.read("arcana", "answer")::Numeric
          daaab = Universal.get("abc")::Numeric
        ARCANA
      }

      before do
        # Maybe we should nest these values in a different crystal reserved for spells?
        user.crystals.dig_set(:arcana, :answer, 321)
      end

      it "modifies variables inline, but does not change the crystal values" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          abc:   { class: :Any, value: "123" },
          s1e23: { class: :Numeric, value: 128 },
          cf84b: { class: :Numeric, value: 326 },
          w9886: { class: :Numeric, value: 326 },
          ucf39: { class: :Numeric, value: 128 },
          je119: { class: :Numeric, value: 321 }, # Unchanged
          h43d4: { class: :Numeric, value: 123 }, # Unchanged
          ga973: { class: :Numeric, value: 4326 },
          d6c8b: { class: :Numeric, value: 4326 },
          b2a68: { class: :Numeric, value: 4326 },
          q5fa3: { class: :Numeric, value: 4326 },
          t0f98: { class: :Numeric, value: 4321 }, # Unchanged
          daaab: { class: :Numeric, value: 123 }, # Unchanged
        })
        expect(ctx[:output]).to eq([])
      end
    end

    describe "#command" do
      let(:code) { 'ee984 = Universal.command("Add whatever")::String' }

      before do
        user.lists.create(name: "TODO")
      end

      it "commands Incantation to do the thing" do
        expect_successful_arcana

        expect(ctx[:vars]).to match_hash({
          ee984: { class: :String, value: "TODO:\n - whatever" },
        })
      end
    end

    describe "#vow command" do
      let(:code) {
        <<-ARCANA
          k16d3 = Universal.vow("command", "", {
            h59a1 = Keyval.new("words", "add it")::Keyval
          })::Vow
        ARCANA
      }

      before do
        user.lists.create(name: "TODO")
      end

      it "commands Incantation to do the thing" do
        expect_successful_arcana

        expect(user.lists.first.list_items.first.name).to eq("it")
      end
    end

    describe "#broadcast_websocket" do
      let(:code) {
        <<-ARCANA
          v305d = Hash.new({
            i785d = Keyval.new("action", "open")::Keyval
          })::Hash
          ldfd0 = Universal.broadcast_websocket("garage", v305d)::Numeric
        ARCANA
      }

      it "commands Incantation to do the thing" do
        expect_successful_arcana

        expect(ctx[:vars]).to match_hash({
          i785d: { class: :Keyval,  value: { "action"=>"open" } },
          v305d: { class: :Hash,    value: { "action"=>"open" } },
          ldfd0: { class: :Numeric, value: 0 },
        })
      end
    end

    describe "#release_vows_by_scope" do
      let(:source_item) {
        agenda = create(:agenda, user: user)
        allow(::AddressBook).to receive(:non_travelable?).and_return(true)
        agenda.agenda_items.create!(
          name:     "TMS",
          kind:     :event,
          start_at: 2.days.from_now.beginning_of_hour,
          end_at:   2.days.from_now.beginning_of_hour + 1.hour,
          location: "Office",
        )
      }

      let(:input_data) { source_item }
      let(:code) {
        <<-ARCANA
          evt = Universal.input_data()::AgendaItem
          removed = Universal.release_vows_by_scope(evt, "agenda-travel-refresh")::Numeric
        ARCANA
      }

      it "destroys every vow with matching (source, scope), regardless of name" do
        user.vows.create!(
          source_item: source_item, name: "🔄 Pick up red wine",
          invoke: "agenda-travel-refresh", execute_at: 1.hour.from_now, offset_seconds: -600,
        )
        user.vows.create!(
          source_item: source_item, name: "🔄 Pick up red wine & milanos",
          invoke: "agenda-travel-refresh", execute_at: 1.hour.from_now, offset_seconds: -600,
        )
        user.vows.create!(
          source_item: source_item, name: "🏠 Drive home",
          invoke: "agenda-travel-nav-home", execute_at: 2.hours.from_now, offset_seconds: -600,
        )

        expect_successful_arcana

        expect(ctx[:vars][:removed][:value]).to eq(2)
        expect(user.vows.where(source_item_id: source_item.id, invoke: "agenda-travel-refresh").count).to eq(0)
        # Untouched: different scope.
        expect(user.vows.where(source_item_id: source_item.id, invoke: "agenda-travel-nav-home").count).to eq(1)
      end

      it "returns 0 when nothing matches" do
        expect_successful_arcana
        expect(ctx[:vars][:removed][:value]).to eq(0)
      end

      context "with except_name" do
        let(:code) {
          <<-ARCANA
            evt = Universal.input_data()::AgendaItem
            keep = String.new("🔄 Pick up red wine & milanos")::String
            removed = Universal.release_vows_by_scope(evt, "agenda-travel-refresh", keep)::Numeric
          ARCANA
        }

        it "keeps the matching row, removes the rest" do
          user.vows.create!(
            source_item: source_item, name: "🔄 Pick up red wine",
            invoke: "agenda-travel-refresh", execute_at: 1.hour.from_now, offset_seconds: -600,
          )
          kept = user.vows.create!(
            source_item: source_item, name: "🔄 Pick up red wine & milanos",
            invoke: "agenda-travel-refresh", execute_at: 1.hour.from_now, offset_seconds: -600,
          )

          expect_successful_arcana

          expect(ctx[:vars][:removed][:value]).to eq(1)
          expect(user.vows.where(source_item_id: source_item.id, invoke: "agenda-travel-refresh").pluck(:id)).to eq([kept.id])
        end
      end
    end

    describe "#invoke" do
      let(:spell_code) {
        <<-ARCANA
          r5ee3 = Array.new({
            rb9ed = String.new("Hello, World!")::String
            ydfcd = Boolean.new(false)::Boolean
            xfaed = Numeric.new(47)::Numeric
          })::Array
        ARCANA
      }
      let!(:spell) {
        ::Spell.create(attunement: "magic:attunement", user: user, code: spell_code)
      }
      let(:code) {
        <<-ARCANA
          e2e54 = Hash.new({
            qe8be = Keyval.keyHash("nest", {
              ne65c = Keyval.keyHash("data", {
                d8e4a = Keyval.new("foo", "attunement")::Keyval
              })::Keyval
            })::Keyval
          })::Hash
          z54c9 = Universal.invoke("magic", e2e54)::Numeric
        ARCANA
      }

      it "invokes the attuned spells" do
        expect_successful_arcana

        expect(ctx[:vars]).to match_hash({
          d8e4a: { class: :Keyval,  value: { foo: "attunement" } },
          ne65c: { class: :Keyval,  value: { data: { foo: "attunement" } } },
          qe8be: { class: :Keyval,  value: { nest: { data: { foo: "attunement" } } } },
          e2e54: { class: :Hash,    value: { nest: { data: { foo: "attunement" } } } },
          z54c9: { class: :Numeric, value: 1 },
        })
        expect(::CastLog.count).to eq(2)
      end
    end

    describe "#looksLike" do
      it "names the type a value or its string form reads as" do
        universal = described_class.new(::Arcana::Casting.new(user, ""))
        {
          { a: 1 }      => :Hash,
          [1]           => :Array,
          nil           => :None,
          "true"        => :Boolean,
          "42"          => :Numeric,
          "4.2"         => :Numeric,
          '{"a": 1}'    => :Hash,
          "2026-08-19"  => :Date,
          "hello there" => :String,
        }.each { |value, type| expect(universal.looksLike(value)).to eq(type), value.inspect }
      end
    end

    describe "#ping, #say, #textMe, #remind" do
      it "routes ping, say and textMe to their channel without invoking :incant" do
        expect(::Arcana).not_to receive(:invoke).with(anything, :incant, anything, anything)
        { ping: :ping, say: :ws, textMe: :sms }.each { |method, channel|
          expect(::Notify).to receive(:broadcast).with(user, "#{method} text", channel)
          ::Arcana.cast(user, "r = Universal.#{method}(\"#{method} text\")::String")
        }
      end

      it "remind pings AND adds to default list" do
        list = user.default_list || user.lists.create!(name: "TODO")
        allow(user).to receive(:default_list).and_return(list)
        expect(::Notify).to receive(:broadcast).with(user, "buy milk", :ping)
        expect(list).to receive(:add_items).with(name: "buy milk")
        ::Arcana.cast(user, <<~'ARCANA')
          r = Universal.remind("buy milk")::String
        ARCANA
      end

      it "ping with a future date makes a vow instead of broadcasting" do
        expect(::Notify).not_to receive(:broadcast)
        expect(::Arcana::Vows).to receive(:add_vow).with(
          user, kind_of(::Time), :broadcast,
          a_hash_including(text: "later text", channel: :ping),
          hash_including(auth: :invoke),
        )
        ::Arcana.cast(user, <<~'ARCANA')
          at = Date.from_now(2, "minutes")::Date
          r = Universal.ping("later text", at)::String
        ARCANA
      end

      it "remind with a future date makes a vow with add_to_list=true" do
        expect(::Notify).not_to receive(:broadcast)
        expect(::Arcana::Vows).to receive(:add_vow).with(
          user, kind_of(::Time), :broadcast,
          a_hash_including(text: "later remind", channel: :ping, add_to_list: true),
          hash_including(auth: :invoke),
        )
        ::Arcana.cast(user, <<~'ARCANA')
          at = Date.from_now(5, "minutes")::Date
          r = Universal.remind("later remind", at)::String
        ARCANA
      end

      it ":broadcast vow invokes Notify.broadcast" do
        expect(::Notify).to receive(:broadcast).with(user, "scheduled hi", :ping)
        ::Arcana::Casting.invoke(user, :broadcast, { text: "scheduled hi", channel: :ping })
      end

      it ":broadcast with add_to_list also adds to default list" do
        list = user.default_list || user.lists.create!(name: "TODO")
        allow(user).to receive(:default_list).and_return(list)
        expect(::Notify).to receive(:broadcast).with(user, "scheduled remind", :ping)
        expect(list).to receive(:add_items).with(name: "scheduled remind")
        ::Arcana::Casting.invoke(
          user, :broadcast,
          { text: "scheduled remind", channel: :ping, add_to_list: true },
        )
      end
    end
  end

  describe "sigils" do
    include ActiveJob::TestHelper

    let(:execute) { ::Arcana.cast(user, code, input_data) }
    let(:user) { User.me }
    let(:code) { 'yf8a6 = Universal.sigil("", {})::Sigil' }
    let(:input_data) { {} }
    let(:ctx) { execute.ctx }

    describe "#sigil" do
      context "with no args" do
        let(:code) {
          <<-ARCANA
            yf8a6 = Universal.sigil("", {
              a5699 = Universal.print("Hello, World!")::String
              a5697 = Universal.print("Goodbye, World!")::String
            })::Sigil
            re82f = yf8a6.cast({})::Any
            c01ab = yf8a6.cast({})::Any
          ARCANA
        }

        it "casts the sigil innards twice" do
          expect_successful_arcana

          expect(ctx[:vars].keys).to contain_exactly(:yf8a6, :a5699, :a5697, :re82f, :c01ab)
          expect(ctx[:vars]).to match_hash({
            yf8a6: { class: :Sigil, value: {
              args:    "",
              content: "a5699 = Universal.print(\"Hello, World!\")::String\na5697 = Universal.print(\"Goodbye, World!\")::String",
            } },
            a5699: { class: :String, value: "Hello, World!" },
            a5697: { class: :String, value: "Goodbye, World!" },
            re82f: { class: :Any, value: "Goodbye, World!" },
            c01ab: { class: :Any, value: "Goodbye, World!" },
          })
          expect(ctx[:output]).to eq(["Hello, World!", "Goodbye, World!", "Hello, World!", "Goodbye, World!"])
        end
      end

      context "with args" do
        let(:code) {
          <<-ARCANA
            yf8a6 = Universal.sigil("name, time_of_day", {
              name = Keyword.Arg("name")::Any
              time = Keyword.Arg("time_of_day")::Any
              greeting = String.new("Good \#{time}, \#{name}!")::String
              j2594 = Keyword.SigilReturn(greeting)::Any
              fa4b8 = Universal.print("This should not exist!")::String
            })::Sigil
            f1 = yf8a6.cast({
              we83a = String.new("Rocco")::String
              k252c = String.new("morning")::String
            })::String
            f2 = yf8a6.cast({
              w5b8c = String.new("Rocco")::String
              w59e0 = String.new("evening")::String
            })::String
            l2d7b = Universal.print("\#{f1} - \#{f2}")::String
          ARCANA
        }

        it "allows using the variables within the sigil" do
          expect_successful_arcana

          expect(ctx[:vars].keys).to contain_exactly(:yf8a6, :we83a, :k252c, :name, :time, :greeting, :j2594, :f1, :w5b8c, :w59e0, :f2, :l2d7b)
          expect(ctx[:vars]).to match_hash({
            yf8a6:    {
              class: :Sigil,
              value: {
                args:    "name, time_of_day",
                content: "name = Keyword.Arg(\"name\")::Any\ntime = Keyword.Arg(\"time_of_day\")::Any\ngreeting = String.new(\"Good \#{time}, \#{name}!\")::String\nj2594 = Keyword.SigilReturn(greeting)::Any\nfa4b8 = Universal.print(\"This should not exist!\")::String",
              },
            },
            we83a:    { class: :String, value: "Rocco" },
            k252c:    { class: :String, value: "morning" },
            name:     { class: :Any, value: "Rocco" },
            time:     { class: :Any, value: "evening" },
            greeting: { class: :String, value: "Good evening, Rocco!" },
            j2594:    { class: :Any, value: "Good evening, Rocco!" },
            f1:       { class: :String, value: "Good morning, Rocco!" },
            w5b8c:    { class: :String, value: "Rocco" },
            w59e0:    { class: :String, value: "evening" },
            f2:       { class: :String, value: "Good evening, Rocco!" },
            l2d7b:    { class: :String, value: "Good morning, Rocco! - Good evening, Rocco!" },
          })
          expect(ctx[:output]).to eq(["Good morning, Rocco! - Good evening, Rocco!"])
        end
      end

      context "with content block" do
        let(:sigil_cast) {
          <<-ARCANA
            nc783 = Spellbook.VerifyGarage("open", {
              v8cc4 = Universal.print("Garage is Open!")::String
              g087a = Universal.command("say Currently open!")::String
            })::Any
          ARCANA
        }
        let(:code) {
          <<-ARCANA
            n6aef = Universal.params()::Array
            state = n6aef.first()::String
            current = Crystal.read("garage", "state")::String
            o4720 = Universal.if({
              ta7ad = Boolean.compare(state, "==", current)::Boolean
            }, {
              x4fac = n6aef.last()::Any
            }, {})::Any
          ARCANA
        }

        it "only executes the innard block when cast by the sigil" do
          expect_successful_arcana

          # set garage to open
          # call
          # verify output
          # set garage to closed
          # call
          # verify NO output
        end
      end
    end
  end

  describe "flow control" do
    let(:user) { User.me }

    def arcana(code) = ::Arcana.cast(user, code, {})

    it "case matches a numeric value against a string When" do
      exe = arcana(
        <<-'ARCANA',
          val = Numeric.new(2)::Numeric
          result = Universal.case(val, {
            a1 = Keyword.When("1", {
              b1 = Universal.print("one")::String
            })::Any
            a2 = Keyword.When("2", {
              b2 = Universal.print("two")::String
            })::Any
          })::Any
        ARCANA
      )
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("two")
    end

    it "loop returns the break value" do
      exe = arcana(
        <<-'ARCANA',
          result = Universal.loop({
            idx = Keyword.Index()::Numeric
            check = Universal.if({
              cond = Boolean.compare(idx, "==", "3")::Boolean
            }, {
              brk = Keyword.Break(idx)::Any
            }, {})::Any
          })::Any
        ARCANA
      )
      expect(exe.ctx.dig(:vars, :result, :value)).to eq(3)
    end

    # `times` maps over the block, so a Numeric cast is the array's length; the
    # count itself is cast to Numeric, so a string literal works too.
    it "times returns the iteration count when it completes naturally" do
      exe = arcana(
        <<-'ARCANA',
          count = Numeric.new(3)::Numeric
          result = Universal.times(count, {
            idx = Keyword.Index()::Numeric
            val = idx.op("+", "1")::Numeric
          })::Numeric
          literal = Universal.times("3", {
            idx2 = Keyword.Index()::Numeric
          })::Numeric
        ARCANA
      )
      expect(exe.ctx.dig(:vars, :result, :value)).to eq(3)
      expect(exe.ctx.dig(:vars, :literal, :value)).to eq(3)
    end

    it "try returns the try block's value and skips the catch block on success" do
      exe = arcana(
        <<-'ARCANA',
          result = Universal.try({
            r = Numeric.new(42)::Numeric
          }, {
            r = Universal.print("should not print")::String
          })::Any
        ARCANA
      )
      expect(exe.ctx[:output]).to eq([])
      expect(exe.ctx.dig(:vars, :result, :value)).to eq(42)
    end

    it "try catches errors, runs the catch block, and exposes the error" do
      stub_request(:get, "http://not-a-real-host.invalid/").to_raise(SocketError.new("boom"))
      exe = arcana(
        <<-'ARCANA',
          result = Universal.try({
            bad = Universal.request("GET", "http://not-a-real-host.invalid", "", "")::Hash
          }, {
            msg = Universal.print("caught it")::String
            err = Universal.get("error")::String
          })::Any
        ARCANA
      )
      expect(exe.ctx[:output]).to include("caught it")
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :error, :value)).to be_a(String).and(be_present)
    end
  end
end
