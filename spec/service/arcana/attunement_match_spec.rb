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

  describe "exclusion" do
    def hit?(attunement, data, scope: :travel)
      described_class.call(attunement, scope, data)
    end

    let(:home) { { action: "departed", departed: "Home", lat: 40.4805, lng: -111.9982 } }
    let(:work) { { action: "departed", departed: "Work", lat: 40.53, lng: -112.01 } }

    # The tokenizer reads a leading `-` per value ("some value isn't this one"),
    # which made `-departed::Home` fire on Home and nowhere else.
    describe "excluding a term" do
      it "matches only events the term does not, however it's written" do
        ["-departed::Home", "!departed::Home", "NOT departed::Home"].each { |term|
          expect(hit?("travel:action::departed #{term}", home)).to be(false), term
          expect(hit?("travel:action::departed #{term}", work)).to be(true), term
        }
      end

      it "excludes trivially when the payload doesn't carry the key" do
        expect(hit?("travel:action::departed -departed::Home", { action: "departed" })).to be(true)
      end

      it "excludes a regex or a nested path the same way" do
        item = { action: "added", list: { name: "Groceries" } }

        expect(hit?("item:action::added -list:name:/^groc/", item, scope: :item)).to be(false)
        expect(hit?("item:action::added -list:name::Claude", item, scope: :item)).to be(true)
      end
    end

    describe "near()" do
      it "matches a payload's coordinates within the radius" do
        expect(hit?("travel:action::departed near(40.4805 -111.9982)", home)).to be(true)
        expect(hit?("travel:action::departed near(40.4805 -111.9982)", work)).to be(false)
        expect(hit?("travel:action::departed near(40.4805, -111.9982, 10km)", work)).to be(true)
      end

      it "excludes like any other term" do
        expect(hit?("travel:action::departed -near(40.4805 -111.9982 550m)", home)).to be(false)
        expect(hit?("travel:action::departed -near(40.4805 -111.9982 550m)", work)).to be(true)
      end

      it "reads under a key path" do
        parked = { tesla: { lat: 40.4805, lng: -111.9982 } }

        expect(hit?("tesla_parked tesla:near(40.4805 -111.9982)", parked, scope: :tesla_parked)).to be(true)
      end

      # "Can't tell" is not "somewhere else": a payload with no coordinates
      # matches neither the place nor its exclusion.
      it "never matches without coordinates" do
        bare = { action: "departed", location: "Home" }

        expect(hit?("travel:action::departed near(40.4805 -111.9982)", bare)).to be(false)
        expect(hit?("travel:action::departed -near(40.4805 -111.9982)", bare)).to be(false)
      end

      it "is refused when its arguments could never work" do
        expect(described_class.fault("travel near(home)")).to include("needs a latitude")
        expect(described_class.fault("travel near(40.4 -111.9 far)")).to include("needs a latitude")
        expect(described_class.fault("travel near(40.4 -111.9 200m)")).to be_nil
      end
    end

    it "reads the scope off an attunement that starts with a bare one" do
      expect(described_class.scope_of("travel action::arrived")).to eq("travel")
      expect(described_class.scope_of("item:list:name::Claude")).to eq("item")
    end
  end

  describe "faults" do
    # The `item` payload as ListItem#arcana_serialize builds it.
    let(:payload) {
      {
        id:      9001,
        name:    "Look at the audit",
        action:  "added",
        list:    { id: 379, name: "Claude", description: nil },
        section: { id: 127, name: "Broker" },
      }
    }

    describe "a key path written with dots" do
      it "names the colon form it should have been" do
        fault = described_class.fault("item:action:added list.name::Claude")

        expect(fault).to include("list.name")
        expect(fault).to include("list:name")
      end

      it "catches one nested behind the scope too" do
        expect(described_class.fault("item:list.name::Claude")).to be_present
      end

      it "passes an attunement whose keys are separated properly" do
        expect(described_class.fault("item:action:added list:name::Claude section:name::Broker")).to be_nil
      end

      it "leaves a dot inside a VALUE alone" do
        [
          "email:from:rocco11nicholls@gmail.com",
          'email:from:"no.reply.alerts@chase.com"',
          "email:from:/Chase@e\\.chase\\.com/",
          "transactions:amount::12.50",
        ].each { |attunement| expect(described_class.fault(attunement)).to be_nil }
      end

      it "leaves a bare term alone, which is a value and not a key" do
        expect(described_class.fault("item:action:added no.reply@chase.com")).to be_nil
      end

      it "leaves the real attunements already running alone" do
        [
          "item:action::added",
          'item:list:name::"Before Bed"',
          "event:add name::Game",
          "event:ANY(add changed) name:ANY(food soda drink)",
          "travel:action::OR(arrived departed)",
          "email:from:venmo subject:/Chelsea Haven paid you/",
          "tesla_shift:shift:N",
          "hass-sensor:location::Doorbell",
        ].each { |attunement| expect(described_class.fault(attunement)).to be_nil }
      end
    end

    describe "a lookout will not save with one" do
      let(:user) { create(:user) }
      let(:conversation) { Conversation.create!(user: user) }

      def lookout_with(attunement)
        Lookout.new(
          user:          user,
          conversation:  conversation,
          body:          "something landed",
          invoked_scope: "item",
          attunement:    attunement,
        )
      end

      it "refuses it, saying which colon form was meant" do
        lookout = lookout_with("item:action:added list.name::Claude")

        expect(lookout).not_to be_valid
        expect(lookout.errors[:attunement].join).to include("list:name")
      end

      it "saves the same lookout once the dots are colons" do
        expect(lookout_with("item:action:added list:name::Claude")).to be_valid
      end
    end

    describe "what the dots would have cost" do
      it "matches nothing as written, and everything once the dots are colons" do
        expect(described_class.call("item:action:added list.name::Claude section.name::Broker", :item, payload)).to be(false)
        expect(described_class.call("item:action:added list:name::Claude section:name::Broker", :item, payload)).to be(true)
      end

      it "does not need the scope repeated on every term" do
        expect(described_class.call("item:action:added name::Claude", :item, payload)).to be(true)
        expect(described_class.call("item:action:added item:list:id::379", :item, payload)).to be(true)
      end
    end
  end

  describe "enchantment invocations" do
    def hears?(attunement, payload)
      described_class.call(attunement, attunement.split(":").first, payload)
    end

    let(:base) {
      { "sleep" => "napping", "loose" => true, "instance" => "Whisper", "archetype" => "Pet" }
    }

    it "tells entering from leaving" do
      off = base.merge("enchantment" => "sleep", "off" => "awake", "to" => "napping")
      expect(hears?("enchantment::Whisper off::awake", off)).to be(true)
      expect(hears?("enchantment::Whisper on::napping", off)).to be(false)
      expect(hears?("enchantment::Kennel off::awake", off)).to be(false)
    end

    it "filters on the rest of the instance, so a spell needs no logic" do
      roaming = base.merge("sign" => "roaming", "on" => "roaming")
      attunement = "enchantment::Whisper on::roaming loose::true"
      expect(hears?(attunement, roaming)).to be(true)
      expect(hears?(attunement, roaming.merge("loose" => false))).to be(false)
    end

    it "hears a timer by name, the archetype across instances, and changed" do
      {
        ["enchantment::Whisper timer::take_cover", { "timer" => "take_cover" }] => true,
        ["enchantment::Whisper timer::wake", { "timer" => "take_cover" }]       => false,
        ["enchantment::Pet on::napping", { "on" => "napping" }]                 => true,
        ["enchantment::Whisper changed::true", { "changed" => true }]           => true,
        ["enchantment::Whisper changed::true", { "on" => "napping" }]           => false,
      }.each { |(attunement, change), heard|
        expect(hears?(attunement, base.merge(change))).to be(heard), attunement
      }
    end

    it "hears a named item coming off a named list" do
      attunement = "item:action::removed list:name::\"Whisper TODO\" name::\"Foodies! 🍖\""
      item = {
        "name"   => "Foodies! 🍖",
        "action" => "removed",
        "list"   => { "id" => 1, "name" => "Whisper TODO" },
      }
      expect(hears?(attunement, item)).to be(true)
      expect(hears?(attunement, item.merge("action" => "added"))).to be(false)
    end
  end
end
