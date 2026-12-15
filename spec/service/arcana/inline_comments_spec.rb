require "rails_helper"

RSpec.describe "Arcana: inline comments", type: :service do
  # Inline comments are standalone `## text` lines preserved by the parser but
  # ignored by the casting and validator. They serialize round-trip so the
  # editor can save them back to the database verbatim.
  describe "inline comments" do
    let(:user) { create(:user) }

    describe "parser" do
      it "recognizes a standalone ## line as an inline comment" do
        lines = Arcana::Parser.from_code("## hello world\n")
        expect(lines.length).to eq(1)
        expect(lines.first).to be_inline_comment
        expect(lines.first.inline_comment).to eq("hello world")
      end

      it "round-trips inline comments through to_s" do
        code = <<~'ARCANA'
          ## This is a comment
          x = String.new("hi")::String
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.length).to eq(2)
        expect(lines[0]).to be_inline_comment
        expect(lines[0].to_s).to eq("## This is a comment")
        expect(lines[1]).not_to be_inline_comment
      end

      it "interleaves comments and statements while preserving order" do
        code = <<~'ARCANA'
          a = String.new("a")::String
          ## between
          b = String.new("b")::String
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.map { |l| l.inline_comment? ? :comment : l.varname }).to eq(
          [:a, :comment, :b],
        )
      end

      it "parses comments nested inside a content block" do
        code = <<~'ARCANA'
          arr = Array.new({
            ## first
            one = String.new("1")::String
            ## second
            two = String.new("2")::String
          })::Array
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.length).to eq(1)
        nested = lines.first.args.first
        expect(nested.length).to eq(4)
        expect(nested[0]).to be_inline_comment
        expect(nested[0].inline_comment).to eq("first")
        expect(nested[2]).to be_inline_comment
        expect(nested[2].inline_comment).to eq("second")
      end
    end

    describe "casting" do
      it "skips inline comments at runtime" do
        code = <<~'ARCANA'
          ## leading comment
          val = String.new("kept")::String
          ## trailing comment
          ret = Universal.return(val)::String
        ARCANA
        result = ::Arcana.cast(user, code)
        expect(result.ctx[:error]).to be_nil
        expect(result.ctx[:return_val]).to eq("kept")
      end

      it "ignores comments inside nested blocks" do
        code = <<~'ARCANA'
          arr = Array.new({
            ## first
            one = String.new("1")::String
            ## second
            two = String.new("2")::String
          })::Array
          ret = Universal.return(arr)::Array
        ARCANA
        result = ::Arcana.cast(user, code)
        expect(result.ctx[:error]).to be_nil
        expect(result.ctx[:return_val]).to eq(%w[1 2])
      end
    end

    describe "depth-based commenting" do
      it "tracks depth from multi-# prefix and round-trips it through to_s" do
        code = "# # x = String.new(\"a\")::String"
        lines = Arcana::Parser.from_code("#{code}\n")
        expect(lines.first.commented_depth).to eq(2)
        expect(lines.first).to be_commented
        expect(lines.first.to_s.strip).to eq(code)
      end

      it "preserves per-line depth across an outer commented block, and round-trips it" do
        code = <<~'ARCANA'
          # outer = Array.new({
            # # inner1 = String.new("a")::String
            # inner2 = String.new("b")::String
          # })::Array
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.first.commented_depth).to eq(1)
        inner = lines.first.args.first
        expect(inner.map(&:commented_depth)).to eq([2, 1])

        expect(lines.map(&:to_s).join("\n") + "\n").to eq(code)
      end

      it "skips depth>0 lines at runtime" do
        code = <<~'ARCANA'
          # # never_runs = String.new("nope")::String
          kept = String.new("kept")::String
          ret = Universal.return(kept)::String
        ARCANA
        result = ::Arcana.cast(user, code)
        expect(result.ctx[:error]).to be_nil
        expect(result.ctx[:return_val]).to eq("kept")
      end
    end

    describe "nested commented round-trip" do
      # The editor relies on the parser keeping each statement's commented state
      # independent: toggling an outer block's `#` must not overwrite the
      # commented state of inner lines on save/load.
      it "preserves an inner-commented line when the outer is uncommented" do
        code = <<~'ARCANA'
          outer = Array.new({
            # inner1 = String.new("a")::String
            inner2 = String.new("b")::String
          })::Array
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.length).to eq(1)
        expect(lines.first).not_to be_commented

        inner = lines.first.args.first
        expect(inner.map(&:varname)).to eq(%i[inner1 inner2])
        expect(inner.map(&:commented?)).to eq([true, false])
      end

      it "preserves the inner-commented line when both outer and inner are commented" do
        code = <<~'ARCANA'
          # outer = Array.new({
            # inner1 = String.new("a")::String
            inner2 = String.new("b")::String
          # })::Array
        ARCANA
        lines = Arcana::Parser.from_code(code)
        expect(lines.length).to eq(1)
        expect(lines.first).to be_commented

        inner = lines.first.args.first
        expect(inner.map(&:commented?)).to eq([true, false])
      end
    end

    describe "validator" do
      it "treats inline comments as a no-op (no errors)" do
        code = <<~'ARCANA'
          ## a comment line
          x = String.new("ok")::String
        ARCANA
        validator = Arcana::Validator.new(code)
        validator.validate
        expect(validator.errors).to be_empty
      end
    end
  end

  # `evalargs` filters commented parsers out of nested arrays, so a receiver's
  # `hash_wrap` never sees a nil.
  describe "commented lines inside blocks" do
    let(:user) { create(:user) }

    it "ignores a commented multi-line entry inside Hash.new" do
      code = <<~'ARCANA'
        map = Hash.new({
          # m_skip = Keyval.keyHash("Skip", {
            # skip_n = Hash.keyval("name", "Skip")::Keyval
          # })::Keyval
          m_keep = Keyval.keyHash("Keep", {
            keep_n = Hash.keyval("name", "Keep")::Keyval
          })::Keyval
        })::Hash
        ret = Universal.return(map)::Hash
      ARCANA
      result = ::Arcana.cast(user, code)
      expect(result.ctx[:error]).to be_nil
      expect(result.ctx[:return_val]).to eq("Keep" => { "name" => "Keep" })
    end

    it "ignores a single commented line inside a Keyval.keyHash inner block" do
      code = <<~'ARCANA'
        pair = Keyval.keyHash("Outer", {
          # commented = Hash.keyval("a", "b")::Keyval
          kept = Hash.keyval("name", "Vitamins")::Keyval
        })::Keyval
        ret = Universal.return(pair)::Hash
      ARCANA
      result = ::Arcana.cast(user, code)
      expect(result.ctx[:error]).to be_nil
      expect(result.ctx[:return_val]).to eq("Outer" => { "name" => "Vitamins" })
    end
  end
end
