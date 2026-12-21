class Arcana::Validator
  Error = Struct.new(:line, :varname, :level, :message, keyword_init: true)

  attr_reader :errors, :warnings, :code, :lines

  # `user_class_names:` are the archetypes the spell's owner defined (Printer,
  # Pet). They're classes for that person only, so the schema can't know them;
  # their methods come from the archetype's definition and aren't checked here.
  def initialize(code, user_sigil_names: [], user_class_names: [])
    @code = code
    @user_sigil_names = user_sigil_names.map(&:to_s)
    @user_class_names = user_class_names.to_set { |name| name.to_s.to_sym }
    @errors = []
    @warnings = []
    @vars = {} # varname => { into: Symbol, line_num: Integer }
    @lines = []
  end

  # `schema:` is schema.txt's text to check against instead of the deployed
  # file, such as a branch's copy that has methods only that branch adds.
  def self.validate(code, schema: nil, **opts)
    validator = schema.nil? ? self : against(schema)
    validator.new(code, **opts).tap(&:validate)
  end

  # A validator class reading its schema from `text`. Every introspection
  # method memoizes on the class it's called on, so a subclass parses and
  # keeps its own copy and never touches the deployed schema's.
  def self.against(text)
    Class.new(self) { define_singleton_method(:schema_lines) { text.to_s.lines } }
  end

  def self.validate!(code, **opts)
    result = validate(code, **opts)
    return result if result.valid?

    messages = result.errors.map { |e| "[#{e.varname}] #{e.message}" }.join("\n")
    raise ::Arcana::CastError, "Arcana validation failed:\n#{messages}"
  end

  def valid?
    @errors.empty?
  end

  def validate
    parse_code
    @lines.each_with_index { |line, idx| validate_line(line, idx) }
    self
  end

  # --- Schema introspection (derived from schema.txt and the casting engine) ---

  def self.schema_classes
    @schema_classes ||= parse_schema_classes
  end

  def self.data_classes
    @data_classes ||= parse_schema_classes(starred_only: true)
  end

  def self.valid_types
    @valid_types ||= schema_classes | Set[:Any, :None]
  end

  def self.valid_objnames
    @valid_objnames ||= schema_classes | Set[:Spellbook, :Keyword]
  end

  def self.keyword_noop_methods
    @keyword_noop_methods ||= begin
      source = File.read(Rails.root.join("app/service/arcana/runes/keyword.rb"))
      methods = Set.new
      source.scan(/when :(\w+) then nil/).each { |m| methods << m[0].to_sym }
      methods
    end
  end

  # Parse schema to find methods that accept content(Keyval|Hash) or content(Keyval)
  # These legitimately take Keyval content blocks as args.
  def self.methods_accepting_keyval_content
    @methods_accepting_keyval_content ||= begin
      result = Set.new
      current_class = nil

      schema_lines.each do |line|
        if (m = line.match(/^\*?\[(\w+)\]/))
          current_class = m[1].to_sym
          next
        end
        next unless current_class

        if (m = line.match(/^\s+[!]?[#.](\w+[!?]?)\((.+)\)/))
          method_name = m[1].to_sym
          args_str = m[2]
          if args_str.match?(/content\([^)]*Keyval[^)]*\)/i)
            result << [current_class, method_name]
          end
        end
      end
      result
    end
  end

  # Parse schema to find data class methods where data() takes a bare Hash (not content)
  def self.data_methods_expecting_content
    @data_methods_expecting_content ||= begin
      result = Set.new
      current_class = nil

      schema_lines.each do |line|
        if (m = line.match(/^\*?\[(\w+)\]/))
          current_class = m[1].to_sym
          next
        end
        next unless current_class
        next unless data_classes.include?(current_class)

        if (m = line.match(/^\s+[!]?[#.]data\((.+)\)/))
          args_str = m[1]
          result << current_class if args_str.match?(/content\(/)
        end
      end
      result
    end
  end

  def self.schema_path
    Rails.root.join("app/service/arcana/schema.txt")
  end

  def self.schema_lines
    File.readlines(schema_path)
  end

  # Returns { ClassSym => { class_methods: { method => [arg_types] }, instance_methods: { method => [arg_types] } } }
  def self.schema_methods
    @schema_methods ||= begin
      classes = {}
      current_class = nil
      schema_lines.each do |line|
        if (m = line.match(/^\*?\[(\w+)\]/))
          current_class = m[1].to_sym
          classes[current_class] ||= { class_methods: {}, instance_methods: {} }
          next
        end
        next unless current_class

        m = line.match(/^\s+!?([#.])(\w+[!?]?)(?:\(((?:[^()]|\([^()]*\))*)\))?/)
        next unless m

        kind = m[1]
        method_name = m[2].to_sym
        args_str = m[3] || ""
        arg_types = parse_arg_types(args_str)

        bucket = kind == "#" ? :class_methods : :instance_methods
        classes[current_class][bucket][method_name] = arg_types
      end
      classes
    end
  end

  # Tokenize an arg list, dropping labels (bare quoted strings) and formatting tokens.
  # Returns array of arg type symbols/strings. Ex: 'Text:"Query" Numeric?(10000):"Limit"' -> [:Text, :Numeric]
  def self.parse_arg_types(args_str)
    return [] if args_str.blank?

    tokens = []
    current = +""
    depth = 0
    in_quote = false
    prev = nil

    args_str.each_char do |c|
      if in_quote
        current << c
        in_quote = false if c == "\"" && prev != "\\"
      elsif c == "\""
        in_quote = true
        current << c
      elsif "([".include?(c)
        depth += 1
        current << c
      elsif ")]".include?(c)
        depth -= 1
        current << c
      elsif c == " " && depth.zero?
        tokens << current.dup unless current.empty?
        current.clear
      else
        current << c
      end
      prev = c
    end
    tokens << current unless current.empty?

    formatting = Set[:TAB, :BR]
    tokens.reject { |t|
      t.match?(/\A"[^"]*"\z/) || formatting.include?(t.to_sym)
    }.map { |t|
      base = t.sub(/[?!]?(?:\([^)]*\))?(?::.*)?\z/, "")
      base.to_sym
    }
  end

  def self.parse_schema_classes(starred_only: false)
    classes = Set.new
    pattern = starred_only ? /^\*\[(\w+)\]/ : /^\*?\[(\w+)\]/
    schema_lines.each do |line|
      match = line.match(pattern)
      classes << match[1].to_sym if match
    end
    classes
  end

  private

  def parse_code
    @lines = Arcana::Parser.from_code(@code) || []
  rescue StandardError => e
    add_error(nil, nil, "Failed to parse Arcana code: #{e.message}")
  end

  def validate_line(line, line_idx, parent_class: nil, parent_method: nil)
    return if line.commented? || line.inline_comment?

    varname = line.varname
    objname = line.objname.to_sym
    methodname = line.methodname.to_sym
    into = line.into.to_sym

    validate_into(line, into)
    validate_varname(line, varname, into)
    validate_objname(line, objname)
    validate_method_exists(line, objname, methodname)
    validate_arg_count(line, objname, methodname)
    validate_arg_types(line, objname, methodname)
    validate_args(line, objname, methodname, parent_class, parent_method)
    validate_content_blocks(line, objname, methodname)

    @vars[varname.to_sym] = { into: into, line_num: line_idx }
  end

  # --- Individual validators ---

  def validate_into(line, into)
    return if self.class.valid_types.include?(into) || @user_class_names.include?(into)

    add_error(line, line.varname, "Invalid type '#{into}'")
  end

  def validate_varname(line, varname, into)
    existing = @vars[varname.to_sym]
    return unless existing

    add_error(line, varname, "Variable '#{varname}' already defined (first used as ::#{existing[:into]})")
  end

  def validate_objname(line, objname)
    if objname.to_s.match?(/\A[A-Z]/)
      return if self.class.valid_objnames.include?(objname) || @user_class_names.include?(objname)

      add_error(line, line.varname, "Unknown class '#{objname}'")
    else
      return if @vars.key?(objname)

      add_error(line, line.varname, "Variable '#{objname}' used before definition")
    end
  end

  # Classes whose methods are dynamic/wildcard — skip method existence check.
  WILDCARD_CLASSES = Set[:Spellbook, :Keyword, :Any, :None, :Universal].freeze
  # Methods always available via Arcana::Runes::Base, regardless of class.
  UNIVERSAL_METHODS = Set[:new, :inspect, :presence].freeze

  def validate_method_exists(line, objname, methodname)
    return if UNIVERSAL_METHODS.include?(methodname)

    if objname.to_s.match?(/\A[A-Z]/)
      return if WILDCARD_CLASSES.include?(objname)
      return unless self.class.schema_methods.key?(objname)

      class_methods = self.class.schema_methods.dig(objname, :class_methods) || {}
      instance_methods = self.class.schema_methods.dig(objname, :instance_methods) || {}

      return if class_methods.key?(methodname)

      if instance_methods.key?(methodname)
        add_error(line, line.varname,
          "Unable to call `#{methodname}` on `#{objname}` as a class method. " \
          "`#{methodname}` is an instance method — call it on a variable: `var.#{methodname}(...)`.")
      else
        add_error(line, line.varname, "Unable to call `#{methodname}` on `#{objname}`")
      end
    else
      var_class = @vars.dig(objname.to_sym, :into)
      return unless var_class

      # The in-browser Arcana editor can't validate instance method calls on
      # `::Any` variables (Any has no schema to dispatch against) — on save
      # it silently strips the call's args AND discards every line that
      # follows. We hit this on slime-colony Setup (spell 372 in prod): a
      # `Universal.if(...)::Any` result fed into `ap.op("+", 1)` chopped
      # ~4500 chars off the spell. Reject these here so the issue surfaces
      # before deploy. Cast the source line to a concrete type instead —
      # e.g. `var = Universal.if(...)::Numeric`.
      if var_class == :Any
        add_error(line, line.varname,
          "Cannot call instance method `#{methodname}` on `::Any` variable `#{objname}`. " \
          "The in-browser Arcana editor silently strips args from `::Any` method calls and " \
          "discards everything that follows on save. Cast the source line to a concrete " \
          "type — e.g. `#{objname} = SomeFn(...)::<Type>` — so the editor can validate " \
          "the call.")
        return
      end

      return if WILDCARD_CLASSES.include?(var_class)
      return unless self.class.schema_methods.key?(var_class)

      instance_methods = self.class.schema_methods.dig(var_class, :instance_methods) || {}
      class_methods = self.class.schema_methods.dig(var_class, :class_methods) || {}

      return if instance_methods.key?(methodname)

      if class_methods.key?(methodname)
        add_error(line, line.varname,
          "Unable to call `#{methodname}` on `::#{var_class}` instance. " \
          "`#{methodname}` is a class method — call it as `#{var_class}.#{methodname}(...)`.")
      else
        add_error(line, line.varname, "Unable to call `#{methodname}` on `::#{var_class}`")
      end
    end
  end

  def validate_arg_types(line, objname, methodname)
    arg_types = lookup_arg_types(objname, methodname)
    return if arg_types.nil?

    line.args.each_with_index do |arg, idx|
      expected = arg_types[idx]
      next if expected.nil?

      validate_arg_against_type(line, objname, methodname, idx, arg, expected)
    end
  end

  # The quoted words in a schema signature (`" ? "`, `"IF"`, `"&&"`) are what the editor draws
  # between the inputs, not inputs. Written into the code they shift every later argument, so
  # `Universal.ternary(cond, " ? ", yes, " : ", no)` reaches the rune with five arguments and
  # raises when the spell runs. A wildcard class is counted too, against the methods its schema
  # does list, since `Universal` is where the labelled forms are.
  def validate_arg_count(line, objname, methodname)
    arg_types = (
      if objname.to_s.match?(/\A[A-Z]/)
        self.class.schema_methods.dig(objname, :class_methods, methodname)
      else
        lookup_arg_types(objname, methodname)
      end
    )
    return if arg_types.nil? || line.args.length <= arg_types.length

    add_error(
      line,
      line.varname,
      "`#{objname}.#{methodname}` takes #{arg_types.length} " \
      "argument#{"s" unless arg_types.length == 1} (#{arg_types.join(", ")}), " \
      "got #{line.args.length}. Quoted words in its schema signature are labels the editor " \
      "draws between inputs, not arguments - leave them out.",
    )
  end

  # Reject content-vs-scalar mismatches. Without this, the in-browser editor
  # silently drops the offending arg on save (variables can't fit a content
  # block widget, and content blocks can't fit a scalar input) — the spell
  # then runs against `Timer.add({})` and breaks at runtime. Slime-colony
  # Setup (spell 304) was the trigger.
  def validate_arg_against_type(line, objname, methodname, idx, arg, expected)
    expected_str = expected.to_s
    expects_content = expected_str.start_with?("content") || expected == :enum_content

    if expects_content
      return if arg.is_a?(::Array)

      add_error(line, line.varname,
        "Arg #{idx + 1} of `#{objname}.#{methodname}` expects a content block `{...}`, " \
        "got `#{arg}`. The Arcana editor silently drops a non-content arg here on save " \
        "(call becomes `#{objname}.#{methodname}(... {} ...)`). Inline the values as " \
        "a content block, or pre-build them and pass via a content block: " \
        "`{ #{arg.is_a?(::String) ? arg : "..."} }`.")
      return
    end

    if arg.is_a?(::Array) && !expected_str.include?("Any")
      add_error(line, line.varname,
        "Arg #{idx + 1} of `#{objname}.#{methodname}` expects `#{expected}`, got a " \
        "content block `{...}`. The Arcana editor silently drops the block on save (call " \
        "becomes `#{objname}.#{methodname}(..., \"\")` or similar). Build a `#{expected}` " \
        "variable first and pass that.")
      return
    end

    if expected == :Text
      return if arg.is_a?(::String) && arg.match?(/\A".*"\z/m)

      add_error(line, line.varname,
        "Arg #{idx + 1} of `#{objname}.#{methodname}` is `Text` — must be a literal string `\"...\"`, " \
        "not a variable reference. (#{objname == :String ? "Use" : "Build the string with"} `String.new(\"...\")` " \
        "to interpolate variables.)")
    end
  end

  def lookup_arg_types(objname, methodname)
    if objname.to_s.match?(/\A[A-Z]/)
      return nil if WILDCARD_CLASSES.include?(objname)
      return nil unless self.class.schema_methods.key?(objname)

      self.class.schema_methods.dig(objname, :class_methods, methodname)
    else
      var_class = @vars.dig(objname.to_sym, :into)
      return nil unless var_class
      return nil if WILDCARD_CLASSES.include?(var_class)

      self.class.schema_methods.dig(var_class, :instance_methods, methodname)
    end
  end

  def validate_args(line, objname, methodname, parent_class, parent_method)
    args = line.args

    validate_no_raw_keyval_blocks(line, objname, methodname, args)
    validate_keyword_usage(line, objname, methodname, parent_class, parent_method)
  end

  def validate_no_raw_keyval_blocks(line, objname, methodname, args)
    # Multi-line Keyval content blocks are valid in Hash.new and methods that
    # declare content(Keyval|Hash) in the schema or in their sigil attunements
    return if objname == :Hash && methodname == :new
    return if self.class.methods_accepting_keyval_content.include?([objname, methodname])
    return if objname == :Spellbook && sigil_accepts_keyval_content?(methodname)
    return if args.length <= 1

    args.each_with_index do |arg, idx|
      next unless arg.is_a?(::Array) && arg.length > 1

      meaningful = arg.reject { |a| a.is_a?(::Arcana::Parser) && (a.commented? || a.inline_comment?) }
      next if meaningful.empty?
      next unless meaningful.all? { |a| a.is_a?(::Arcana::Parser) && a.objname.to_sym == :Keyval }

      add_error(line, line.varname,
        "Arg #{idx + 1}: Raw Keyval content block passed as positional argument. " \
        "Use Hash.new({...}) to create a Hash variable first, then pass the variable.")
    end
  end

  KEYWORD_VALID_PARENTS = {
    Item:     [:sigilParams, :splat],
    NamedArg: [:sigilParams, :sigil],
    When:     [:case],
    Else:     [:case],
  }.freeze

  def validate_keyword_usage(line, objname, methodname, parent_class, parent_method)
    return unless objname == :Keyword
    return unless self.class.keyword_noop_methods.include?(methodname)

    # Check if this keyword is in a valid parent context
    valid_parents = KEYWORD_VALID_PARENTS[methodname]
    return if valid_parents&.include?(parent_method)

    add_warning(line, line.varname,
      "Keyword.#{methodname}() is a no-op in most contexts. " \
      "In enumerations, use Keyword.Object() for the current element.")
  end

  def validate_content_blocks(line, objname, methodname)
    line.args.each do |arg|
      next unless arg.is_a?(::Array)

      arg.each_with_index do |nested_line, idx|
        next unless nested_line.is_a?(::Arcana::Parser)

        validate_line(nested_line, idx, parent_class: objname, parent_method: methodname)
      end
    end
  end

  def sigil_accepts_keyval_content?(method_name)
    # Whether a Spellbook sigil's attunement declares content(Keyval|Hash) or content(Hash|Keyval)
    @sigil_attunements ||= begin
      spells = User.me.spells.active.enabled.sigils
      spells.each_with_object({}) { |spell, h|
        # Normalize name the same way by_method_name does
        normalized = spell.name.gsub(/\W+/, "").gsub(" ", "_")
        h[normalized] = spell.attunement
      }
    rescue StandardError
      {}
    end

    attunement = @sigil_attunements[method_name.to_s]
    return false unless attunement

    attunement.match?(/content\([^)]*(?:Keyval|Hash)[^)]*\)/i)
  end

  # --- Helpers ---

  def add_error(line, varname, message)
    @errors << Error.new(line: line, varname: varname, level: :error, message: message)
  end

  def add_warning(line, varname, message)
    @warnings << Error.new(line: line, varname: varname, level: :warning, message: message)
  end
end
