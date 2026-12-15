RSpec.describe Arcana::Runes::Keyword do
  let(:user) { User.me }

  def arcana(code, input_data={})
    ::Arcana.cast(user, code, input_data)
  end

  # ── NamedArg in sigilParams ────────────────────────────────────

  describe "NamedArg" do
    it "extracts named args from input_data by key" do
      exe = arcana(<<-'ARCANA', { "color" => "blue", "size" => 42 })
        result = Universal.sigilParams({
          c = Keyword.NamedArg("color")::String
          s = Keyword.NamedArg("size")::Numeric
        })::Array
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :c, :value)).to eq("blue")
      expect(exe.ctx.dig(:vars, :s, :value)).to eq(42)
    end

    it "returns type default when key is missing from input_data" do
      exe = arcana(<<-'ARCANA', { "color" => "red" })
        result = Universal.sigilParams({
          c = Keyword.NamedArg("color")::String
          s = Keyword.NamedArg("size")::Numeric
        })::Array
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :c, :value)).to eq("red")
      expect(exe.ctx.dig(:vars, :s, :value)).to eq(0) # nil cast to Numeric
    end

    it "works with empty input_data" do
      exe = arcana(<<-'ARCANA', {})
        result = Universal.sigilParams({
          c = Keyword.NamedArg("color")::String
        })::Array
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :c, :value)).to eq("") # nil cast to String
    end

    it "can mix NamedArg and positional Item" do
      exe = arcana(<<-'ARCANA', { params: ["first"], "color" => "green" })
        result = Universal.sigilParams({
          pos = Keyword.Item()::String
          named = Keyword.NamedArg("color")::String
        })::Array
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :pos, :value)).to eq("first")
      expect(exe.ctx.dig(:vars, :named, :value)).to eq("green")
    end
  end

  # ── Else in case/when ──────────────────────────────────────────

  describe "Else" do
    it "executes Else block when no When matches" do
      exe = arcana(<<-'ARCANA')
        val = String.new("unknown")::String
        result = Universal.case(val, {
          a1 = Keyword.When("known", {
            b1 = Universal.print("found")::String
          })::Any
          a2 = Keyword.Else({
            b2 = Universal.print("fallback")::String
          })::Any
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("fallback")
      expect(exe.ctx[:output]).to eq(["fallback"])
    end

    it "does not execute Else when a When matches" do
      exe = arcana(<<-'ARCANA')
        val = String.new("apple")::String
        result = Universal.case(val, {
          a1 = Keyword.When("apple", {
            b1 = Universal.print("matched")::String
          })::Any
          a2 = Keyword.Else({
            b2 = Universal.print("fallback")::String
          })::Any
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("matched")
      expect(exe.ctx[:output]).to eq(["matched"])
    end

    it "Else works alongside multiple When blocks" do
      exe = arcana(<<-'ARCANA')
        val = String.new("cherry")::String
        result = Universal.case(val, {
          a1 = Keyword.When("apple", {
            b1 = Universal.print("apple")::String
          })::Any
          a2 = Keyword.When("banana", {
            b2 = Universal.print("banana")::String
          })::Any
          a3 = Keyword.Else({
            b3 = Universal.print("other fruit")::String
          })::Any
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("other fruit")
    end

    it "legacy When else string still works" do
      exe = arcana(<<-'ARCANA')
        val = String.new("unknown")::String
        result = Universal.case(val, {
          a1 = Keyword.When("known", {
            b1 = Universal.print("found")::String
          })::Any
          a2 = Keyword.When("else", {
            b2 = Universal.print("legacy fallback")::String
          })::Any
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("legacy fallback")
    end
  end

  # ── Dynamic named Keyword methods ──────────────────────────────

  describe "dynamic named keyword methods" do
    it "evaluates the arg and returns the value" do
      exe = arcana(<<-'ARCANA')
        r = Keyword.my_key("hello")::String
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :r, :value)).to eq("hello")
    end

    it "returns nil when no args" do
      exe = arcana(<<-'ARCANA')
        r = Keyword.my_key()::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :r, :value)).to eq(nil)
    end
  end
end
