require "rails_helper"

# Familiar refuses an attunement naming a scope that isn't in KNOWN_SCOPES, because
# one that doesn't exist can never fire and the person would never find out.
# That only holds while the list matches reality, so this greps the app for
# every scope actually invoked and fails when one is missing.
#
# If this fails after you add an invocation: add the scope to KNOWN_SCOPES, and add
# a row to docs/arcana_attunement_syntax.md so Familiar knows what its payload carries.
RSpec.describe Arcana::AttunementMatch do
  # `Arcana.invoke(user, :scope, ...)` and the `invoke_scope(:scope, ...)`
  # controller helper. Interpolated and variable scopes are skipped - they can't
  # be read statically, and every one in the app today is a literal.
  def invoked_scopes
    # `[^,\n]` rather than `[^,]`: a negated class matches newlines in Ruby, so
    # the greedy version happily spans from an `Arcana.invoke(` on one line to a
    # symbol fifty lines below and reports scopes that don't exist.
    #
    # The `\s*` either side of the first argument is what lets a wrapped call
    # be seen at all. Four scopes were invoked from calls whose arguments
    # start on the next line, so the grep found none of them and the list it
    # guards sat four short - which is not a list being out of date, it is the
    # guard reporting on a subset of the app and passing.
    patterns = [
      /Arcana\.invoke\(\s*[^,\n]+,\s*:(\w+)/,
      /invoke_scope\(:(\w+)/,
    ]
    Rails.root.glob("app/**/*.rb").flat_map { |path|
      body = File.read(path)
      patterns.flat_map { |rx| body.scan(rx).flatten }
    }.uniq.sort
  end

  it "lists every scope the app actually invokes" do
    missing = invoked_scopes - described_class::KNOWN_SCOPES

    expect(missing).to be_empty,
      "these scopes are invoked but not in KNOWN_SCOPES, so Familiar would refuse " \
      "a valid attunement for them: #{missing.inspect}"
  end

  it "documents every scope it claims to know" do
    documented = Rails.root.join("docs/arcana_attunement_syntax.md").read
    undocumented = described_class::KNOWN_SCOPES.reject { |s| documented.include?("`#{s}`") }

    expect(undocumented).to be_empty,
      "Familiar is told these scopes are valid but the guide doesn't say what they " \
      "carry, so it would be guessing at keys: #{undocumented.inspect}"
  end

  # KNOWN_SCOPES can only ever cover what the app invokes itself. /arcana/webhook
  # takes the scope off the request, so Home Assistant and anything else posting
  # in names its own, and no grep of app code will ever find those. A spell
  # already attuned to one is what proves it fires.
  describe "scopes an integration fires" do
    let(:user) { create(:user) }

    def spell!(attunement, enabled: true, owner: user)
      Spell.create!(
        user: owner, name: "T#{attunement.object_id}", attunement: attunement,
        code: "// noop", enabled: enabled
      )
    end

    before { Rails.cache.clear }

    it "accepts one the person has a spell attuned to" do
      spell!("hass-sensor:location:doorbell")

      expect(described_class.known_scope?("hass-sensor", user: user)).to be(true)
    end

    it "refuses one nothing is attuned to" do
      expect(described_class.known_scope?("hass-sensor", user: user)).to be(false)
    end

    it "still refuses without a user to check against" do
      spell!("hass-sensor:location:doorbell")

      expect(described_class.known_scope?("hass-sensor")).to be(false)
    end

    it "doesn't leak another person's integrations" do
      spell!("hass-sensor", owner: create(:user))

      expect(described_class.known_scope?("hass-sensor", user: user)).to be(false)
    end

    it "ignores a disabled spell, which is no evidence the scope still fires" do
      spell!("hass-sensor", enabled: false)

      expect(described_class.known_scope?("hass-sensor", user: user)).to be(false)
    end

    # A sigil's "attunement" is a type signature, and its leading segment
    # (`sigil(...`) is not a scope anything invokes.
    it "ignores sigil signatures" do
      spell!('sigil("Temp" TAB Numeric)::Boolean')

      expect(described_class.wired_scopes(user)).to be_empty
    end

    it "keeps accepting the app's own scopes with no spell at all" do
      expect(described_class.known_scope?("chore_completion", user: user)).to be(true)
    end
  end
end
