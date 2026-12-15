RSpec.describe Arcana::Runes::Hash do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) {
    <<-ARCANA
      n7c03 = Hash.new({
        bad73 = Keyval.new("foo", "bar")::Keyval
        o9d36 = Keyval.new("hi", "low")::Keyval
        l0033 = Keyval.new("k", "bai")::Keyval
      })::Hash
    ARCANA
  }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Hash]
  #   #new(content(Keyval [Keyval.new]))
  #   #keyval(String Any)::Keyval
  #   .length::Numeric
  #   .merge(Hash)
  #   .keys::Array
  #   .dig(content(String|Numeric [String.new Numeric.new]))::Any
  #   .get(String)::Any
  #   .set!(String "=" Any)
  #   .del!(String)
  #   .filter(content(["Key"::String "Value"::Any "Index"::Numeric)])
  #   .each(content(["Key"::String "Value"::Any "Index"::Numeric)])
  #   .map(content(["Key"::String "Value"::Any "Index"::Numeric)])::Array
  #   .any?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean
  #   .none?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean
  #   .all?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean

  describe "#new" do
    it "stores the values as key/val pairs" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "#parse" do
    let(:code) {
      <<-ARCANA
        ee7a2 = Hash.parse("{ channel: "SocketChannel", user_id: 1, channel_id: "garage", state: "closed", connection_state: "receive", match_list: [], named_captures: {} }")::Hash
      ARCANA
    }

    it "returns a proper hash" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :ee7a2, :value).keys.map(&:to_sym)).to contain_exactly(:channel, :user_id, :channel_id, :state, :connection_state, :match_list, :named_captures)
      expect(ctx[:output]).to eq([])
    end
  end

  # Standard JSON, quoted keys, space after the colon — what every non-Ruby
  # producer emits. Python's `json.dumps` uses `", "` / `": "` by default, so
  # anything coming back from Home Assistant looks like this. It parsed to `{}`
  # until 25 Aug 2026: the bare-key rewrite (`{foo: 1}` → `{"foo": 1}`) also
  # matched the TOKEN standing in for an already-quoted key and wrapped it a
  # second time. The specs above all used bare keys or Ruby's compact `to_json`,
  # neither of which has the space that triggers it.
  describe ".parse on standard JSON" do
    {
      "spaced, quoted keys"  => '{"ok": true, "camera": "camera.doorbell_fluent", "note": ""}',
      "compact, quoted keys" => '{"ok":true,"camera":"camera.doorbell_fluent","note":""}',
      "mixed spacing"        => '{"ok": true,"camera":"camera.doorbell_fluent", "note": ""}',
    }.each do |label, json|
      it "reads #{label}" do
        parsed = described_class.parse(json)

        expect(parsed[:ok]).to be(true)
        expect(parsed[:camera]).to eq("camera.doorbell_fluent")
        expect(parsed[:note]).to eq("")
      end
    end

    it "keeps nulls, numbers and nested objects intact" do
      parsed = described_class.parse(
        '{"off_by_seconds": 0, "shrunk": null, "inner": {"a": 1}, "list": [1, 2]}',
      )

      expect(parsed[:off_by_seconds]).to eq(0)
      expect(parsed[:shrunk]).to be_nil
      expect(parsed[:inner][:a]).to eq(1)
      expect(parsed[:list]).to eq([1, 2])
    end

    # A value with a colon-space inside it must survive untouched — the rewrite
    # applies to keys, and a quoted value is not one.
    it "leaves a colon inside a value alone" do
      parsed = described_class.parse('{"note": "Frame from 12:03:21 PM on Aug 24."}')

      expect(parsed[:note]).to eq("Frame from 12:03:21 PM on Aug 24.")
    end

    it "still quotes a genuinely bare key" do
      expect(described_class.parse("{foo: 1, bar: 2}")).to eq("foo" => 1, "bar" => 2)
    end

    # The payload that found this: base64 runs to hundreds of KB and is full of
    # "/" and "+", and the whole thing sits inside one quoted value.
    it "reads a frame carrying a large base64 image" do
      b64 = Base64.strict_encode64("\xFF\xD8\xFF\xE0".b + Random.new(3).bytes(60_000))
      parsed = described_class.parse(%({"ok": true, "bytes": 60004, "image_b64": "#{b64}"}))

      expect(parsed[:ok]).to be(true)
      expect(parsed[:image_b64]).to eq(b64)
    end
  end

  describe ".length" do
    before do
      code << "r817a = n7c03.length()::Numeric"
    end

    it "returns the number of items in the hash" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :r817a])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        r817a: { class: :Numeric, value: 3 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".dig" do
    let(:code) {
      <<-ARCANA
        ia567 = Hash.new({
          xe891 = Keyval.new("foo", "bar")::Keyval
          x7802 = Keyval.new("sup", "boom")::Keyval
          m9851 = Keyval.keyHash("nest", {
            saf93 = Keyval.new("deep", "layer")::Keyval
            i47c8 = Keyval.keyHash("deeper", {
              o99f1 = Keyval.new("foo", "bar")::Keyval
              j3552 = Keyval.new("boom", "sup")::Keyval
            })::Keyval
          })::Keyval
        })::Hash
        d1a4f = ia567.dig({
          f5d8d = String.new("nest")::String
          e2883 = String.new("deeper")::String
          q3d8d = String.new("boom")::String
        })::Any
      ARCANA
    }

    it "returns the item at the bottom of the dig" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xe891: { class: :Keyval, value: { foo: "bar" } },
        x7802: { class: :Keyval, value: { sup: "boom" } },
        saf93: { class: :Keyval, value: { deep: "layer" } },
        o99f1: { class: :Keyval, value: { foo: "bar" } },
        j3552: { class: :Keyval, value: { boom: "sup" } },
        i47c8: { class: :Keyval, value: {
          deeper: { foo: "bar", boom: "sup" },
        } },
        m9851: { class: :Keyval, value: {
          nest: {
            deep:   "layer",
            deeper: { foo: "bar", boom: "sup" },
          },
        } },
        ia567: { class: :Hash, value: {
          foo:  "bar",
          sup:  "boom",
          nest: {
            deep:   "layer",
            deeper: { foo: "bar", boom: "sup" },
          },
        } },
        f5d8d: { class: :String, value: "nest" },
        e2883: { class: :String, value: "deeper" },
        q3d8d: { class: :String, value: "boom" },
        d1a4f: { class: :Any, value: "sup" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".merge" do
    before do
      code << <<-ARCANA
        je296 = Hash.new({
          q1634 = Keyval.new("new", "thing")::Keyval
          z20a3 = Keyval.new("some", "item")::Keyval
          a5129 = Keyval.new("cool", "stuff")::Keyval
        })::Hash
        h36ee = n7c03.merge(je296)::Hash
      ARCANA
    end

    it "merges two hashes together" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :q1634, :z20a3, :a5129, :je296, :h36ee])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        q1634: { class: :Keyval, value: { new: "thing" } },
        z20a3: { class: :Keyval, value: { some: "item" } },
        a5129: { class: :Keyval, value: { cool: "stuff" } },
        je296: { class: :Hash, value: { new: "thing", some: "item", cool: "stuff" } },
        h36ee: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai", new: "thing", some: "item", cool: "stuff" } },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".keys" do
    before do
      code << "r817a = n7c03.keys()::Array"
    end

    it "returns the keys of the hash" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :r817a])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        r817a: { class: :Array, value: ["foo", "hi", "k"] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".get" do
    before do
      code << "r817a = n7c03.get(\"foo\")::Any"
    end

    it "returns the value of the specified key" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :r817a])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        r817a: { class: :Any, value: "bar" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".set!" do
    before do
      code << "r817a = n7c03.set!(\"foo\", \"bing\")::Hash\n"
      code << "r817b = n7c03.set!(\"stuff\", \"item\")::Hash\n"
    end

    it "sets the value of the specified key" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :r817a, :r817b])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bing", hi: "low", k: "bai", stuff: "item" } },
        r817a: { class: :Hash, value: { foo: "bing", hi: "low", k: "bai" } },
        r817b: { class: :Hash, value: { foo: "bing", hi: "low", k: "bai", stuff: "item" } },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".del!" do
    before do
      code << "r817a = n7c03.del!(\"foo\")::Hash\n"
    end

    it "removes the key/value pair from the hash by key" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :r817a])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { hi: "low", k: "bai" } },
        r817a: { class: :Hash, value: { hi: "low", k: "bai" } },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".filter" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.filter({
          lf3d2 = Keyword.Index()::Numeric
          ee0d3 = Boolean.compare(lf3d2, ">", "0")::Boolean
        })::Hash
      ARCANA
    end

    it "returns the new hash based on passing conditions" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :lf3d2, :ee0d3, :hd4c1])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        lf3d2: { class: :Numeric, value: 2 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Hash, value: { hi: "low", k: "bai" } },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".map" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.map({
          lf3d2 = Keyword.Index()::Numeric
          ee0d3 = Boolean.compare(lf3d2, ">", "0")::Boolean
        })::Array
      ARCANA
    end

    it "returns an array of the values from each block" do
      expect_successful_arcana
      expect(ctx[:vars].keys).to eq([:bad73, :o9d36, :l0033, :n7c03, :lf3d2, :ee0d3, :hd4c1])
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        lf3d2: { class: :Numeric, value: 2 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Array, value: [false, true, true] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".any?" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.any?({
          v3b3f = Keyword.Value()::String
          mb1a3 = v3b3f.length()::Numeric
          ee0d3 = Boolean.compare(mb1a3, ">", "2")::Boolean
        })::Boolean
      ARCANA
    end

    it "returns truthiness if there is any matching condition" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        v3b3f: { class: :String, value: "bar" },
        mb1a3: { class: :Numeric, value: 3 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".none?" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.none?({
          v3b3f = Keyword.Value()::String
          mb1a3 = v3b3f.length()::Numeric
          ee0d3 = Boolean.compare(mb1a3, ">", "2")::Boolean
        })::Boolean
      ARCANA
    end

    it "returns truthiness if there is any matching condition" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        v3b3f: { class: :String, value: "bar" },
        mb1a3: { class: :Numeric, value: 3 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".all?" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.all?({
          v3b3f = Keyword.Value()::String
          mb1a3 = v3b3f.length()::Numeric
          ee0d3 = Boolean.compare(mb1a3, ">", "2")::Boolean
        })::Boolean
      ARCANA
    end

    it "returns truthiness if there is any matching condition" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        v3b3f: { class: :String, value: "bai" },
        mb1a3: { class: :Numeric, value: 3 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".each" do
    before do
      code << <<-ARCANA
        hd4c1 = n7c03.each({
          v3b3f = Keyword.Value()::String
          mb1a3 = v3b3f.length()::Numeric
          ee0d3 = Boolean.compare(mb1a3, ">", "2")::Boolean
        })::Boolean
      ARCANA
    end

    it "returns truthiness if there is any matching condition" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        bad73: { class: :Keyval, value: { foo: "bar" } },
        o9d36: { class: :Keyval, value: { hi: "low" } },
        l0033: { class: :Keyval, value: { k: "bai" } },
        n7c03: { class: :Hash, value: { foo: "bar", hi: "low", k: "bai" } },
        v3b3f: { class: :String, value: "bai" },
        mb1a3: { class: :Numeric, value: 3 },
        ee0d3: { class: :Boolean, value: true },
        hd4c1: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "filter and key?" do
    it "filters entries and checks for a key" do
      exe = ::Arcana.cast(
        user,
        <<-'ARCANA',
          h = Hash.new({
            k1 = Keyval.new("a", "1")::Keyval
            k2 = Keyval.new("b", "2")::Keyval
            k3 = Keyval.new("c", "3")::Keyval
          })::Hash
          r = h.filter({
            v = Keyword.Value()::Any
            cond = Boolean.compare(v, "!=", "2")::Boolean
          })::Hash
          has = h.key?("a")::Boolean
          missing = h.key?("missing")::Boolean
        ARCANA
        {},
      )
      expect(exe.ctx.dig(:vars, :r, :value)).to eq({ "a" => "1", "c" => "3" })
      expect(exe.ctx.dig(:vars, :has, :value)).to be(true)
      expect(exe.ctx.dig(:vars, :missing, :value)).to be(false)
    end
  end
end
