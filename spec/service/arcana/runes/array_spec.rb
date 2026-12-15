RSpec.describe Arcana::Runes::Array do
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

  # [Array]
  #   #new(content)
  #   #from_length(Numeric)
  #   .length::Numeric
  #   .combine(Array)
  #   .get(Numeric)::Any
  #   .set(Numeric "=" Any)::Array
  #   .set!(Numeric "=" Any)::Any
  #   .del!(Numeric)
  #   .dig(content(String|Numeric [String.new Numeric.new]))::Any
  #   .pop!::Any
  #   .push!(Any)
  #   .shift!::Any
  #   .unshift!(Any)
  #   .shuffle::Any
  #   .shuffle!::Any
  #   .sample::Any
  #   .min::Numeric
  #   .max::Numeric
  #   .sum::Numeric
  #   .join(String)::String
  #   .select(content(["Object"::Any "Index"::Numeric]))::Array
  #   .each(content(["Object"::Any "Index"::Numeric]))
  #   .map(content(["Object"::Any "Index"::Numeric]))
  #   .find(content(["Object"::Any "Index"::Numeric]))::Any
  #   .any?(content(["Object"::Any "Index"::Numeric]))::Boolean
  #   .none?(content(["Object"::Any "Index"::Numeric]))::Boolean
  #   .all?(content(["Object"::Any "Index"::Numeric]))::Boolean
  #   .sort_by(content(["Object"::Any "Index"::Numeric]))
  #   .sort_by!(content(["Object"::Any "Index"::Numeric]))
  #   .sort(["Ascending" "Descending" "Reverse" "Random"])
  #   .sort!(["Ascending" "Descending" "Reverse" "Random"])

  describe "#new" do
    it "stores the items" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "#from_length" do
    let(:code) { "r5ee3 = Array.from_length(5)::Array" }

    it "creates an array of nil of the desired length" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        r5ee3: { class: :Array, value: [nil, nil, nil, nil, nil] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".first" do
    before do
      code << "r817a = r5ee3.first()::Any"
    end

    it "returns the first item" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Any, value: "Hello, World!" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".last" do
    before do
      code << "r817a = r5ee3.last()::Any"
    end

    it "returns the last item" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Any, value: 47 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".include?" do
    before do
      code << "r817a = r5ee3.include?(\"Hello, World!\")::Boolean"
    end

    it "returns whether the array has the item" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".length" do
    before do
      code << "r817a = r5ee3.length()::Numeric"
    end

    it "returns the number of items in the hash" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Numeric, value: 3 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".dig" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          rb9ed = String.new("Hello, World!")::String
          ydfcd = Boolean.new(false)::Boolean
          xfaed = Numeric.new(47)::Numeric
        })::Array
        q877f = Array.new({
          t6996 = String.new("Hello, World!")::String
          n0dfd = String.new("Goodbye, World!")::String
        })::Array
        y14ae = Array.new({
          z085d = String.new("Food")::String
          kf5ff = String.new("Bar")::String
          w6f77 = String.new("Ting")::String
          t3c68 = Hash.new({
            g79cb = Keyval.new("foo", "bar")::Keyval
            td346 = Keyval.new("thing", "sup")::Keyval
            o06eb = Keyval.new("hello", "world")::Keyval
            pa52a = Keyval.new("arr", q877f)::Keyval
          })::Hash
        })::Array
        p363f = y14ae.dig({
          wd697 = Numeric.new(3)::Numeric
          b26f5 = String.new("arr")::String
          d55ec = Numeric.new(0)::Numeric
        })::Any
      ARCANA
    }

    it "returns the item at the bottom of the dig" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        t6996: { class: :String, value: "Hello, World!" },
        n0dfd: { class: :String, value: "Goodbye, World!" },
        q877f: { class: :Array, value: ["Hello, World!", "Goodbye, World!"] },
        z085d: { class: :String, value: "Food" },
        kf5ff: { class: :String, value: "Bar" },
        w6f77: { class: :String, value: "Ting" },
        g79cb: { class: :Keyval, value: { foo: "bar" } },
        td346: { class: :Keyval, value: { thing: "sup" } },
        o06eb: { class: :Keyval, value: { hello: "world" } },
        pa52a: { class: :Keyval, value: { arr: ["Hello, World!", "Goodbye, World!"] } },
        t3c68: { class: :Hash, value: { foo: "bar", thing: "sup", hello: "world", arr: ["Hello, World!", "Goodbye, World!"] } },
        y14ae: { class: :Array, value: ["Food", "Bar", "Ting", { "foo" => "bar", "thing" => "sup", "hello" => "world", "arr" => ["Hello, World!", "Goodbye, World!"] }] },
        wd697: { class: :Numeric, value: 3 },
        b26f5: { class: :String, value: "arr" },
        d55ec: { class: :Numeric, value: 0 },
        p363f: { class: :Any, value: "Hello, World!" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".splat" do
    let(:code) {
      <<-ARCANA
        f1697 = Array.new({
          g653e = String.new("Sam")::String
          f8bef = String.new("trick")::String
          acc05 = String.new("5")::String
        })::Array
        f256d = f1697.splat({
          who = Keyword.Item()::String
          what = Keyword.Item()::String
          when = Keyword.Item()::Numeric
        })::Array
        z7cc9 = Universal.get("who")::Any
      ARCANA
    }

    it "assigns the variables from the array" do
      expect_successful_arcana

      expect(ctx[:vars].slice(:who, :what, :when, :z7cc9)).to match_hash({
        who:   { class: :String, value: "Sam" },
        what:  { class: :String, value: "trick" },
        when:  { class: :Numeric, value: 5 },
        z7cc9: { class: :Any, value: "Sam" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".combine" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          rb9ed = String.new("Hello, World!")::String
          ydfcd = Boolean.new(false)::Boolean
          xfaed = Numeric.new(47)::Numeric
        })::Array
        q877f = Array.new({
          t6996 = String.new("Hello, World!")::String
          n0dfd = String.new("Goodbye, World!")::String
        })::Array
        y14ae = Array.new({
          z085d = String.new("Food")::String
          kf5ff = String.new("Bar")::String
          w6f77 = String.new("Ting")::String
          t3c68 = Hash.new({
            g79cb = Keyval.new("foo", "bar")::Keyval
            td346 = Keyval.new("thing", "sup")::Keyval
            o06eb = Keyval.new("hello", "world")::Keyval
            pa52a = Keyval.new("arr", q877f)::Keyval
          })::Hash
        })::Array
        p363f = y14ae.combine(r5ee3)::Array
      ARCANA
    }

    it "adds the two arrays together" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        t6996: { class: :String, value: "Hello, World!" },
        n0dfd: { class: :String, value: "Goodbye, World!" },
        q877f: { class: :Array, value: ["Hello, World!", "Goodbye, World!"] },
        z085d: { class: :String, value: "Food" },
        kf5ff: { class: :String, value: "Bar" },
        w6f77: { class: :String, value: "Ting" },
        g79cb: { class: :Keyval, value: { foo: "bar" } },
        td346: { class: :Keyval, value: { thing: "sup" } },
        o06eb: { class: :Keyval, value: { hello: "world" } },
        pa52a: { class: :Keyval, value: { arr: ["Hello, World!", "Goodbye, World!"] } },
        t3c68: { class: :Hash, value: { foo: "bar", thing: "sup", hello: "world", arr: ["Hello, World!", "Goodbye, World!"] } },
        y14ae: { class: :Array, value: ["Food", "Bar", "Ting", { "foo" => "bar", "thing" => "sup", "hello" => "world", "arr" => ["Hello, World!", "Goodbye, World!"] }] },
        p363f: { class: :Array, value: ["Food", "Bar", "Ting", { "foo" => "bar", "thing" => "sup", "hello" => "world", "arr" => ["Hello, World!", "Goodbye, World!"] }, "Hello, World!", false, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".get" do
    before do
      code << "r817a = r5ee3.get(1)::Any"
    end

    it "returns the value of the specified key" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Any, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".set" do
    before do
      code << "r817a = r5ee3.set(1, \"Goodbye, World!\")::Any"
    end

    it "returns the value of the specified key" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Any, value: ["Hello, World!", "Goodbye, World!", 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".set!" do
    before do
      code << "r817a = r5ee3.set!(1, \"Goodbye, World!\")::Any"
    end

    it "returns the value of the specified key" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", "Goodbye, World!", 47] },
        r817a: { class: :Any, value: ["Hello, World!", "Goodbye, World!", 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".del!" do
    before do
      code << "r817a = r5ee3.del!(1)::Any"
    end

    it "removes the value at the specified index" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", 47] },
        r817a: { class: :Any, value: ["Hello, World!", 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".shift!" do
    before do
      code << "r817a = r5ee3.shift!(1)::Any"
    end

    it "removes the first value" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [false, 47] },
        r817a: { class: :Any, value: ["Hello, World!"] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".pop!" do
    before do
      code << "r817a = r5ee3.pop!()::Any"
    end

    it "removes the last value" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false] },
        r817a: { class: :Any, value: 47 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".push!" do
    before do
      code << "r817a = r5ee3.push!(17)::Any"
    end

    it "adds to the end, modifying in place" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47, 17] },
        r817a: { class: :Any, value: ["Hello, World!", false, 47, 17] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".prepend!" do
    before do
      code << "r817a = r5ee3.prepend!(17)::Any"
    end

    it "adds to the beginning, modifying in place" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [17, "Hello, World!", false, 47] },
        r817a: { class: :Any, value: [17, "Hello, World!", false, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".push" do
    before do
      code << "r817a = r5ee3.push(17)::Array"
    end

    it "adds to the end" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Array, value: ["Hello, World!", false, 47, 17] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".prepend" do
    before do
      code << "r817a = r5ee3.prepend(17)::Array"
    end

    it "adds to the beginning" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Array, value: [17, "Hello, World!", false, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".shuffle" do
    before do
      code << "r817a = r5ee3.shuffle()::Array"
    end

    it "shuffles the order" do
      expect_successful_arcana
      shuffled = ctx.dig(:vars, :r817a, :value)
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Array, value: shuffled },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".shuffle!" do
    before do
      code << "r817a = r5ee3.shuffle!()::Array"
    end

    it "shuffles the order" do
      expect_successful_arcana
      shuffled = ctx.dig(:vars, :r817a, :value)
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: shuffled },
        r817a: { class: :Array, value: shuffled },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sample" do
    before do
      code << "r817a = r5ee3.sample()::Any"
    end

    it "pulls a random value" do
      expect_successful_arcana
      sampled = ctx.dig(:vars, :r817a, :value)
      expect(["Hello, World!", false, 47]).to include(sampled)
      expect(ctx[:vars]).to match_hash({
        rb9ed: { class: :String, value: "Hello, World!" },
        ydfcd: { class: :Boolean, value: false },
        xfaed: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: ["Hello, World!", false, 47] },
        r817a: { class: :Any, value: sampled },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".min" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
      ARCANA
    }

    before do
      code << "r817a = r5ee3.min()::Numeric"
    end

    it "pulls the lowest value" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        r817a: { class: :Numeric, value: 16 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".max" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
      ARCANA
    }

    before do
      code << "r817a = r5ee3.max()::Numeric"
    end

    it "pulls the highest value" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        r817a: { class: :Numeric, value: 47 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sum" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
      ARCANA
    }

    before do
      code << "r817a = r5ee3.sum()::Numeric"
    end

    it "adds all of the values together" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        r817a: { class: :Numeric, value: 95 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".join" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
      ARCANA
    }

    before do
      code << "r817a = r5ee3.join(\", \")::String"
    end

    it "adds all of the values together" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        r817a: { class: :String, value: "32, 16, 47" },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".select" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.select({
          d5ab6 = Keyword.Object()::Numeric
          xf68d = Boolean.compare(d5ab6, ">", "20")::Boolean
        })::Array
      ARCANA
    }

    it "returns a new array with only the matching values" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        d5ab6: { class: :Numeric, value: 47 },
        xf68d: { class: :Boolean, value: true },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [32, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".map" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.map({
          d5ab6 = Keyword.Object()::Numeric
          b7ad4 = d5ab6.op("*", 2)::Numeric
        })::Array
      ARCANA
    }

    it "returns a new array with the modified values" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        d5ab6: { class: :Numeric, value: 47 },
        b7ad4: { class: :Numeric, value: 94 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [64, 32, 94] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".find" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.find({
          d5ab6 = Keyword.Object()::Numeric
          xf68d = Boolean.compare(d5ab6, "<", "20")::Boolean
        })::Any
      ARCANA
    }

    it "returns first object that matches" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        d5ab6: { class: :Numeric, value: 16 },
        xf68d: { class: :Boolean, value: true },
        nba83: { class: :Any, value: 16 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".any?" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.any?({
          d5ab6 = Keyword.Object()::Numeric
          xf68d = Boolean.compare(d5ab6, "<", "20")::Boolean
        })::Boolean
      ARCANA
    }

    it "returns first object that matches" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        d5ab6: { class: :Numeric, value: 16 },
        xf68d: { class: :Boolean, value: true },
        nba83: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".none?" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.none?({
          d5ab6 = Keyword.Object()::Numeric
          xf68d = Boolean.compare(d5ab6, "<", "20")::Boolean
        })::Boolean
      ARCANA
    }

    it "returns first object that matches" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        d5ab6: { class: :Numeric, value: 16 },
        xf68d: { class: :Boolean, value: true },
        nba83: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".all?" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.all?({
          d5ab6 = Keyword.Object()::Numeric
          xf68d = Boolean.compare(d5ab6, ">", "20")::Boolean
        })::Boolean
      ARCANA
    }

    it "returns first object that matches" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        d5ab6: { class: :Numeric, value: 16 },
        xf68d: { class: :Boolean, value: false },
        nba83: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort_by" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort_by({
          d5ab6 = Keyword.Object()::Numeric
        })::Array
      ARCANA
    }

    it "returns a new array with only the matching values" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        d5ab6: { class: :Numeric, value: 47 },
        nba83: { class: :Array, value: [16, 32, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort_by!" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort_by!({
          d5ab6 = Keyword.Object()::Numeric
        })::Array
      ARCANA
    }

    it "returns a new array with only the matching values" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [16, 32, 47] },
        d5ab6: { class: :Numeric, value: 47 },
        nba83: { class: :Array, value: [16, 32, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort Ascending" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort("Ascending")::Array
      ARCANA
    }

    it "sorts array by Ascending" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [16, 32, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort Descending" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort("Descending")::Array
      ARCANA
    }

    it "sorts array by Descending" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [47, 32, 16] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort Reverse" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort("Reverse")::Array
      ARCANA
    }

    it "sorts array by Reverse" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [47, 16, 32] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort Random" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort("Random")::Array
      ARCANA
    }

    it "sorts array by Random" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :nba83, :value).sort).to contain_exactly(16, 32, 47)

      expect(ctx[:output]).to eq([])
    end
  end

  describe ".sort! Ascending" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.sort!("Ascending")::Array
      ARCANA
    }

    it "sorts array by Ascending in place" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        r5ee3: { class: :Array, value: [16, 32, 47] },
        nba83: { class: :Array, value: [16, 32, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe ".each" do
    let(:code) {
      <<-ARCANA
        r5ee3 = Array.new({
          xfaea = Numeric.new(32)::Numeric
          xfaeb = Numeric.new(16)::Numeric
          xfaec = Numeric.new(47)::Numeric
        })::Array
        nba83 = r5ee3.each({
          d5ab6 = Keyword.Object()::Numeric
          b7ad4 = d5ab6.op("*", 2)::Numeric
        })::Array
      ARCANA
    }

    it "returns a new array with the modified values" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        xfaea: { class: :Numeric, value: 32 },
        xfaeb: { class: :Numeric, value: 16 },
        xfaec: { class: :Numeric, value: 47 },
        d5ab6: { class: :Numeric, value: 47 },
        b7ad4: { class: :Numeric, value: 94 },
        r5ee3: { class: :Array, value: [32, 16, 47] },
        nba83: { class: :Array, value: [32, 16, 47] },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "finding, sorting and indexing" do
    def value_of(code) = ::Arcana.cast(user, code, {}).ctx.dig(:vars, :r, :value)

    def expect_rows(rows)
      rows.each { |code, expected| expect(value_of(code)).to eq(expected), code }
    end

    it "finds a falsy-looking 0, and returns nil when nothing matches" do
      code = <<-'ARCANA'
        arr = Array.new({
          a1 = Numeric.new(1)::Numeric
          a2 = Numeric.new(0)::Numeric
          a3 = Numeric.new(3)::Numeric
        })::Array
        found = arr.find({
          item = Keyword.Value()::Numeric
          r = Boolean.compare(item, "==", "TARGET")::Boolean
        })::Any
      ARCANA

      found = ->(target) {
        ::Arcana.cast(user, code.sub("TARGET", target), {}).ctx.dig(:vars, :found, :value)
      }
      expect(found.call("0")).to eq(0)
      expect(found.call("5")).to be_nil
    end

    it "sorts strings in either direction" do
      code = <<-'ARCANA'
        arr = Array.new({
          a1 = String.new("banana")::String
          a2 = String.new("apple")::String
          a3 = String.new("cherry")::String
        })::Array
        r = arr.sort("DIRECTION")::Array
      ARCANA

      expect_rows([
        [code.sub("DIRECTION", "Ascending"), ["apple", "banana", "cherry"]],
        [code.sub("DIRECTION", "Descending"), ["cherry", "banana", "apple"]],
      ])
    end

    it "returns the index of a string or numeric element, cast to 0 when absent" do
      strings = <<-'ARCANA'
        arr = Array.new({
          a1 = String.new("a")::String
          a2 = String.new("b")::String
          a3 = String.new("c")::String
        })::Array
        r = arr.index("TARGET")::Numeric
      ARCANA
      numbers = <<-'ARCANA'
        arr = Array.new({
          a1 = Numeric.new(10)::Numeric
          a2 = Numeric.new(20)::Numeric
          a3 = Numeric.new(30)::Numeric
        })::Array
        target = Numeric.new(20)::Numeric
        r = arr.index(target)::Numeric
      ARCANA

      expect_rows([
        [strings.sub("TARGET", "b"), 1],
        [strings.sub("TARGET", "z"), 0],
        [numbers, 1],
      ])
    end
  end
end
