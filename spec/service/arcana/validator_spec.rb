RSpec.describe Arcana::Validator do
  def validate(code, **opts)
    Arcana::Validator.validate(code, **opts)
  end

  def expect_valid(code, **opts)
    result = validate(code, **opts)
    expect(result.errors).to be_empty, result.errors.map(&:message).join("\n")
    result
  end

  def expect_error(code, pattern, **opts)
    result = validate(code, **opts)
    matching = result.errors.select { |e| e.message.match?(pattern) }
    expect(matching).not_to be_empty,
      "Expected error matching #{pattern.inspect} but got: #{result.errors.map(&:message).inspect}"
    result
  end

  def expect_warning(code, pattern, **opts)
    result = validate(code, **opts)
    matching = result.warnings.select { |e| e.message.match?(pattern) }
    expect(matching).not_to be_empty,
      "Expected warning matching #{pattern.inspect} but got warnings: #{result.warnings.map(&:message).inspect}"
    result
  end

  describe "valid code" do
    it "accepts each well-formed shape" do
      {
        "assignment and method call"            => 'x = String.new("hello")::String',
        "Hash.new with Keyval content block"    => <<~'ARCANA',
          h = Hash.new({
            a1 = Keyval.new("key", "value")::Keyval
          })::Hash
        ARCANA
        "ActionEvent.create with content block" => <<~'ARCANA',
          evt = ActionEvent.create({
            a1 = ActionEventData.name("Test")::ActionEventData
            a2 = ActionEventData.notes("Notes")::ActionEventData
          })::ActionEvent
        ARCANA
        "Summons.create with a Hash variable"   => <<~'ARCANA',
          params = Hash.keyval("source", "test")::Hash
          p = Summons.create("Title", params, {
            q1 = SummonsQuestion.text("Question", "default")::SummonsQuestion
          }, true)::Summons
        ARCANA
        "ActionEventData.data content block"    => <<~'ARCANA',
          h = Hash.keyval("key", "val")::Hash
          evt = ActionEvent.create({
            a1 = ActionEventData.data({
              a2 = Universal.ref(h)::Hash
            })::ActionEventData
          })::ActionEvent
        ARCANA
        "Universal.if with content blocks"      => <<~'ARCANA',
          cond = Boolean.new(true)::Boolean
          r = Universal.if({
            a1 = Universal.ref(cond)::Boolean
          }, {
            a2 = String.new("yes")::String
          }, {
            a3 = String.new("no")::String
          })::Any
        ARCANA
        "Spellbook calls"                       => 'r = Spellbook.MyFunction("arg1", "arg2")::Hash',
        "Keyword.Object in enumeration"         => <<~'ARCANA',
          arr = Array.new({
            a1 = String.new("x")::String
          })::Array
          r = arr.select({
            item = Keyword.Object()::String
            b1 = item.contains?("x")::Boolean
          })::Array
        ARCANA
        "chained operations"                    => <<~'ARCANA',
          x = Numeric.new(5)::Numeric
          y = Numeric.op(x, "+", 3)::Numeric
          z = y.round(2)::Numeric
          b = z.positive?()::Boolean
        ARCANA
        "escaped quotes inside a string arg"    => <<~'ARCANA',
          msg = String.new("Not done")::String
          sent = Universal.command("Ping me \"#{msg}\"")::String
        ARCANA
      }.each { |shape, code|
        result = validate(code.strip)
        expect(result.errors).to be_empty, "#{shape}: #{result.errors.map(&:message).join("\n")}"
      }
    end
  end

  describe "invalid casts" do
    it "rejects unknown cast types" do
      expect_error('x = String.new("hi")::Foo', /Invalid type 'Foo'/)
    end

    it "accepts Any as cast" do
      expect_valid('x = Crystal.write("a", "b", "c")::Any')
    end
  end

  describe "instance method on ::Any variable" do
    # The in-browser Arcana editor silently strips args from `someAnyVar.method(...)`
    # calls AND drops every line after on save. The validator must reject these
    # so the issue surfaces before deploy.
    it "rejects calling an instance method on an Any-typed variable" do
      expect_error(<<~'ARCANA'.strip, /Cannot call instance method `op` on `::Any` variable `x`/)
        x = Universal.if({c = Boolean.compare(1, ">", 0)::Boolean}, {a = Numeric.new(1)::Numeric}, {b = Numeric.new(2)::Numeric})::Any
        y = x.op("+", 1)::Numeric
      ARCANA
    end

    it "accepts when the source line casts the result to a concrete type" do
      expect_valid(<<~'ARCANA'.strip)
        x = Universal.if({c = Boolean.compare(1, ">", 0)::Boolean}, {a = Numeric.new(1)::Numeric}, {b = Numeric.new(2)::Numeric})::Numeric
        y = x.op("+", 1)::Numeric
      ARCANA
    end

    it "accepts universal methods (presence/new/inspect) on Any vars" do
      expect_valid(<<~'ARCANA'.strip)
        x = Crystal.write("a", "b", "c")::Any
        y = x.presence()::Any
      ARCANA
    end
  end

  describe "variable reuse" do
    it "rejects duplicate variable names" do
      expect_error(<<~'ARCANA'.strip, /Variable 'x' already defined/)
        x = String.new("a")::String
        x = String.new("b")::String
      ARCANA
    end
  end

  describe "variable references" do
    it "rejects use of undefined variables" do
      expect_error('y = undefined_var.get("key")::String', /Variable 'undefined_var' used before definition/)
    end

    it "accepts variables defined earlier" do
      expect_valid(<<~'ARCANA'.strip)
        h = Hash.new({
          a1 = Keyval.new("k", "v")::Keyval
        })::Hash
        v = h.get("k")::String
      ARCANA
    end
  end

  describe "unknown classes" do
    it "rejects unknown class names" do
      expect_error('x = FakeClass.method()::String', /Unknown class 'FakeClass'/)
    end

    it "knows the person's own classes when given them" do
      code = <<~'ARCANA'.strip
        usePrinter = Printer.find("Printer")::Printer
        busy = usePrinter.active?()::Boolean
      ARCANA

      expect_valid(code, user_class_names: ["Printer"])
      expect_error(code, /Unknown class 'Printer'/)
    end
  end

  describe "against a schema given as text" do
    let(:branch) {
      "#{File.read(described_class.schema_path)}[Shelf]\n  #count(String:Item)::Numeric\n"
    }
    let(:code) { "left = Shelf.count(\"Sprite\")::Numeric" }

    it "knows the classes and methods that text adds" do
      expect_valid(code, schema: branch)
      expect_error("left = Shelf.restock(\"Sprite\")::Numeric", /Unable to call `restock`/, schema: branch)
    end

    it "leaves the deployed schema as it was" do
      validate(code, schema: branch)

      expect_error(code, /Unknown class 'Shelf'/)
    end
  end

  describe "content block vs positional arg detection" do
    it "rejects raw Keyval content block as Summons.create data arg" do
      expect_error(<<~'ARCANA'.strip, /Raw Keyval content block/)
        p = Summons.create("Title", {
          a1 = Keyval.new("source", "test")::Keyval
          a2 = Keyval.new("action", "add")::Keyval
        }, {
          q1 = SummonsQuestion.text("Q", "")::SummonsQuestion
        }, true)::Summons
      ARCANA
    end

    it "rejects Keyval content block in non-Hash.new context" do
      # Summons.create data arg should not be a Keyval content block
      expect_error(<<~'ARCANA'.strip, /Raw Keyval content block/)
        p = Summons.create("Title", {
          a1 = Keyval.new("key", "val")::Keyval
          a2 = Keyval.new("key2", "val2")::Keyval
        }, {
          q1 = SummonsQuestion.text("Q", "")::SummonsQuestion
        }, true)::Summons
      ARCANA
    end

    it "allows Keyval content block in methods that accept content(Keyval)" do
      # Universal.vow accepts content(Keyval|Hash) per schema
      expect_valid(<<~'ARCANA'.strip)
        r = Universal.vow("scope", "", {
          a1 = Keyval.new("key", "val")::Keyval
          a2 = Keyval.new("key2", "val2")::Keyval
        })::Vow
      ARCANA
    end

    it "allows Keyval content block in Hash.new" do
      expect_valid(<<~'ARCANA'.strip)
        h = Hash.new({
          a1 = Keyval.new("source", "test")::Keyval
          a2 = Keyval.new("action", "add")::Keyval
        })::Hash
      ARCANA
    end
  end

  describe "ActionEventData.data bare variable" do
    # Passing a non-content arg where the schema declares `content(...)` is now
    # an error: the in-browser editor silently drops the arg on save (the call
    # becomes `.data({})`) and the spell breaks at runtime. The fix is to wrap
    # the value in a content block, as the second spec below shows.
    it "errors when passing bare variable instead of content block" do
      expect_error(<<~'ARCANA'.strip, /expects a content block/)
        h = Hash.keyval("key", "val")::Hash
        evt = ActionEvent.create({
          a1 = ActionEventData.data(h)::ActionEventData
        })::ActionEvent
      ARCANA
    end

    it "does not warn when using content block with Universal.ref" do
      result = validate(<<~'ARCANA'.strip)
        h = Hash.keyval("key", "val")::Hash
        evt = ActionEvent.create({
          a1 = ActionEventData.data({
            a2 = Universal.ref(h)::Hash
          })::ActionEventData
        })::ActionEvent
      ARCANA
      matching = result.warnings.select { |w| w.message.match?(/ActionEventData/) }
      expect(matching).to be_empty
    end
  end

  describe "content-vs-scalar arg-type mismatch" do
    # Regression: spell 304 (Slime Colony — Setup) opened in the Arcana editor,
    # saved without edits, and started returning errors because
    # `Timer.add(turnAttrs)` (Hash variable into a content arg) became
    # `Timer.add({})` and `set_meta(page, {evIdKv = ...})` (content block into
    # a Hash arg) became `set_meta(page, "")`. The editor widget for the
    # declared type can't carry the user's value, so it drops it on save.
    it "errors when a variable is passed where the schema requires a content block" do
      expect_error(<<~'ARCANA'.strip, /expects a content block/)
        turnAttrs = Hash.new({
          tn = Keyval.new("name", "Turn")::Keyval
        })::Hash
        turnMade = Timer.add(turnAttrs)::Timer
      ARCANA
    end

    it "accepts the inlined-content fix for the Timer.add case" do
      expect_valid(<<~'ARCANA'.strip)
        turnMade = Timer.add({
          tn = Keyval.new("name", "Turn")::Keyval
        })::Timer
      ARCANA
    end

    it "errors when a content block is passed where the schema requires a scalar (Hash)" do
      expect_error(<<~'ARCANA'.strip, /expects `Hash`/)
        page = TimerPage.find("slime-colony")::TimerPage
        evMeta = TimerPage.set_meta(page, {
          evIdKv = Keyval.new("action_event_id", 1)::Keyval
        })::TimerPage
      ARCANA
    end

    it "accepts the pre-built Hash variable fix for the set_meta case" do
      expect_valid(<<~'ARCANA'.strip)
        page = TimerPage.find("slime-colony")::TimerPage
        patch = Hash.new({
          evIdKv = Keyval.new("action_event_id", 1)::Keyval
        })::Hash
        evMeta = TimerPage.set_meta(page, patch)::TimerPage
      ARCANA
    end
  end

  describe "Keyword.Item warning" do
    it "warns about Keyword.Item() being a no-op" do
      expect_warning(<<~'ARCANA'.strip, /Keyword\.Item\(\) is a no-op/)
        arr = Array.new({
          a1 = String.new("x")::String
        })::Array
        r = arr.select({
          item = Keyword.Item()::String
          b1 = item.contains?("x")::Boolean
        })::Array
      ARCANA
    end
  end

  describe "method existence" do
    it "rejects calling an instance method as a class method" do
      expect_error(
        <<~'ARCANA'.strip,
          d = Date.now()::Date
          s = Date.format(d, "%Y-%m-%d")::String
        ARCANA
        /Unable to call .*format.* on .*Date.* class method/,
      )
    end

    it "rejects an unknown method on a known class" do
      expect_error(
        'x = String.totally_made_up("a")::String',
        /Unable to call .*totally_made_up.* on .*String/,
      )
    end

    it "rejects an unknown instance method on a typed variable" do
      expect_error(
        <<~'ARCANA'.strip,
          n = Numeric.new(5)::Numeric
          x = n.nonsense()::Numeric
        ARCANA
        /Unable to call .*nonsense.* on .*Numeric/,
      )
    end

    it "rejects calling a class method as an instance method" do
      expect_error(
        <<~'ARCANA'.strip,
          d = Date.now()::Date
          d2 = d.ago(1, "days")::Date
        ARCANA
        /Unable to call .*ago.* on .*Date.* instance/,
      )
    end

    it "accepts instance methods called on a typed variable" do
      expect_valid(<<~'ARCANA'.strip)
        d = Date.now()::Date
        s = d.format("%Y-%m-%d")::String
      ARCANA
    end

    it "accepts class methods called on the class" do
      expect_valid(<<~'ARCANA'.strip)
        d = Date.now()::Date
        a = Date.ago(7, "days")::Date
      ARCANA
    end

    it "allows wildcard classes (Spellbook, Keyword, Universal) without checking methods" do
      expect_valid(<<~'ARCANA'.strip)
        x = Universal.print("hi")::String
        y = Spellbook.my_unknown_function()::Any
      ARCANA
    end
  end

  describe "schema labels written as arguments" do
    it "rejects a ternary with its ? and : labels as arguments" do
      expect_error(
        <<~ARCANA.strip,
          late = Boolean.new(true)::Boolean
          note = Universal.ternary(late, " ? ", "running late", " : ", "")::String
        ARCANA
        /`Universal.ternary` takes 3 arguments .*got 5/,
      )
    end

    it "rejects the && label in Boolean.and" do
      expect_error(
        <<~ARCANA.strip,
          a = Boolean.new(true)::Boolean
          b = Boolean.new(false)::Boolean
          both = Boolean.and(a, "&&", b)::Boolean
        ARCANA
        /`Boolean.and` takes 2 arguments .*got 3/,
      )
    end

    it "accepts a ternary, a compare and an and without labels" do
      expect_valid(<<~ARCANA.strip)
        late = Boolean.new(true)::Boolean
        note = Universal.ternary(late, "running late", "")::String
        big = Boolean.compare(3, ">", 2)::Boolean
        both = Boolean.and(late, big)::Boolean
      ARCANA
    end
  end

  describe "Text argument must be a literal" do
    it "rejects passing a variable into a Text-typed arg" do
      expect_error(
        <<~'ARCANA'.strip,
          q = String.new("name::Whisper")::String
          n = ActionEvent.bulk_destroy(q, 10)::Numeric
        ARCANA
        /is .*Text.*must be a literal string/,
      )
    end

    it "accepts a literal string into a Text-typed arg" do
      expect_valid(<<~'ARCANA'.strip)
        n = ActionEvent.bulk_destroy("name::Whisper", 10)::Numeric
      ARCANA
    end

    it "accepts a literal with interpolation into a Text-typed arg" do
      expect_valid(<<~'ARCANA'.strip)
        cutoff = String.new("2026-05-12")::String
        n = ActionEvent.bulk_destroy("name::Whisper timestamp<'#{cutoff}'", 10)::Numeric
      ARCANA
    end
  end

  describe "validate! raises on errors" do
    it "raises Arcana::CastError with all error messages" do
      expect {
        Arcana::Validator.validate!('x = FakeClass.method()::Foo')
      }.to raise_error(Arcana::CastError, /Invalid type.*Unknown class/m)
    end

    it "does not raise on warnings-only" do
      # Keyword.Item outside a splat/sigilParams context is a no-op (warning).
      expect {
        Arcana::Validator.validate!(<<~'ARCANA'.strip)
          stray = Keyword.Item()::Any
        ARCANA
      }.not_to raise_error
    end
  end
end
