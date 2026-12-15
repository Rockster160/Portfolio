RSpec.describe Arcana::Runes::Boolean do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) { "" }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Boolean]::checkbox
  #   #new(Any::Boolean)
  #   #eq(Any "==" Any)
  #   #or(Any "||" Any)
  #   #and(Any "&&" Any)
  #   #not("NOT" Any)
  #   #compare(Any ["==" "!=" ">" "<" ">=" "<="] Any)

  context "new with casted vals" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(1)::Numeric
        n7526 = String.new("1")::Numeric
        dfa1f = Boolean.eq(n7526, j7fce)::Boolean
      ARCANA
    }

    it "compares different types" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 1 },
        n7526: { class: :Numeric, value: 1 },
        dfa1f: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "new with different vals" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(1)::Numeric
        n7526 = String.new("1")::String
        dfa1f = Boolean.eq(n7526, j7fce)::Boolean
      ARCANA
    }

    it "compares different types" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 1 },
        n7526: { class: :String, value: "1" },
        dfa1f: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "eq(Any '==' Any)" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(1)::Numeric
        n7526 = String.new("1")::Numeric
        dfa1f = Boolean.eq(n7526, j7fce)::Boolean
      ARCANA
    }

    it "compares same types" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 1 },
        n7526: { class: :Numeric, value: 1 },
        dfa1f: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "or(Any '||' Any)" do
    let(:code) {
      <<-ARCANA
        j7fce = Boolean.new(false)::Boolean
        n7526 = String.new("1")::Numeric
        dfa1f = Boolean.or(j7fce, n7526)::Boolean
      ARCANA
    }

    it "returns the value, not only bools" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Boolean, value: false },
        n7526: { class: :Numeric, value: 1 },
        dfa1f: { class: :Boolean, value: true },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "and(Any '&&' Any)" do
    let(:code) {
      <<-ARCANA
        j7fce = Boolean.new(false)::Boolean
        n7526 = String.new("1")::Numeric
        dfa1f = Boolean.and(n7526, j7fce)::Boolean
      ARCANA
    }

    it "returns the value, not only bools" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Boolean, value: false },
        n7526: { class: :Numeric, value: 1 },
        dfa1f: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "not('NOT' Any)" do
    let(:code) {
      <<-ARCANA
        n7526 = String.new("1")::Numeric
        dfa1f = Boolean.not(n7526)::Boolean
      ARCANA
    }

    it "returns the value, not only bools" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        n7526: { class: :Numeric, value: 1 },
        dfa1f: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "compare(Any ['==' '!=' '>' '<' '>=' '<='] Any)" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(5)::Numeric
        n7526 = Numeric.new(3)::Numeric
        dfa1f = Boolean.compare(n7526, ">", j7fce)::Boolean
      ARCANA
    }

    it "compares different types" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 5 },
        n7526: { class: :Numeric, value: 3 },
        dfa1f: { class: :Boolean, value: false },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "comparing values of different types" do
    def value_of(code) = ::Arcana.cast(user, code, {}).ctx.dig(:vars, :r, :value)

    def expect_rows(rows)
      rows.each { |code, expected| expect(value_of(code)).to eq(expected), code }
    end

    # Two declared values, then `r` set by the comparison given.
    def pair(type, a, b, compare)
      "a = #{type}.new(#{a})::#{type}\nb = #{type}.new(#{b})::#{type}\nr = #{compare}::Boolean"
    end

    # Booleans bypass `.presence`, so false is not treated as blank.
    it "eq compares strings and booleans by value" do
      expect_rows([
        ['r = Boolean.eq("hello", "hello")::Boolean', true],
        ['r = Boolean.eq("hello", "world")::Boolean', false],
        [pair(:Boolean, false, false, "Boolean.eq(a, b)"), true],
        [pair(:Boolean, true, false, "Boolean.eq(a, b)"), false],
      ])
    end

    it "compare magic-casts across numeric and string operands" do
      expect_rows([
        ["a = Numeric.new(2)::Numeric\nr = Boolean.compare(a, \"==\", \"2\")::Boolean", true],
        [pair(:Numeric, 2, 2, 'Boolean.compare(a, "==", b)'), true],
        ['r = Boolean.compare("2", "==", "2")::Boolean', true],
        ["a = Numeric.new(2)::Numeric\nr = Boolean.compare(a, \"!=\", \"3\")::Boolean", true],
        ["a = Numeric.new(5)::Numeric\nr = Boolean.compare(a, \">\", \"3\")::Boolean", true],
      ])
    end
  end
end
