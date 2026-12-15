RSpec.describe Spell do
  include ActiveJob::TestHelper

  let(:admin) { User.me }
  let(:other_user) {
    User.find_or_create_by!(username: :luffy) { |u|
      u.password = :password
      u.password_confirmation = :password
    }
  }

  def expect_attunements(user, scope, invoke_data, expected_attunements)
    @attunements = []
    invoke_data_parsed = Tokenizing::InvokeData.parse(invoke_data, as: user)
    serialized = Tokenizing::InvokeData.serialize(invoke_data_parsed, use_global_id: false)

    @spells.select { |spell|
      next false unless spell.user_id == user.id

      did_match = spell.attunement_match?(scope) { |sub_attunement|
        next true if sub_attunement == scope.to_s

        if scope == :monitor && invoke_data_parsed.is_a?(::Hash) && invoke_data_parsed[:channel].present?
          next true if sub_attunement.match?(/\A\s*monitor::?#{Regexp.escape(invoke_data_parsed[:channel].to_s)}\s*\z/)
        end

        ::Tokenizing::Matcher.new(sub_attunement, { scope => serialized }).match?
      }

      did_match
    }.each { |spell| @attunements << spell.attunement }

    expect(@attunements).to match_array(expected_attunements)
  end

  context "with basic invocations" do
    before do
      @spells = Spell.create([
        { user: other_user, attunement: "travel" },
        { user: admin, attunement: "travel" },
        { user: admin, attunement: "travel:depart:home" },
        { user: admin, attunement: "travel:depart" },
        { user: admin, attunement: "travel:arrive" },
        { user: admin, attunement: "travel:arrive:home" },
        { user: admin, attunement: "travel:home" },
        { user: admin, attunement: "travel:arrive:!home" },
        { user: admin, attunement: "event:name:ANY(food soda drink alcohol treat snack)" },
        { user: admin, attunement: "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)" },
        { user: admin, attunement: "email:from:amazon subject:deliver" },
        { user: admin, attunement: "email:from:blah subject:deliver" },
        { user: admin, attunement: "subject:deliver" },
        { user: admin, attunement: "email:body:\"awesome socks\"" },
        { user: admin, attunement: "incant:/(?<direction>open|close|toggle)( (?:the|my))? garage/" },
        { user: admin, attunement: "incant:/Set the house( to)? (?<temp>\\d+)( degrees?) ?(this|that|other) ?(this|matters)?.*?/" },
        { user: admin, attunement: "incant:\"Do the things\"" },
        { user: admin, attunement: "incant:~/^Checkup$/" },
        { user: admin, attunement: "incant:ANY(~/^Checkup$/ ~/^Result$/)" },
        { user: admin, attunement: "event:/food|drink|snack|treat|alcohol/ note:/(?<text>.*?)(((?<cals>\d+) ?cals?))?/" },
        { user: admin, attunement: "event:note:/(?<text>.*?)(((?<cals>\d+) ?cals?))?/" },
        { user: admin, attunement: "event:/food|drink|snack|treat|alcohol/" },
        { user: admin, attunement: "incant:OR(/is the garage (open|closed)/ /check garage/)" },
        { user: admin, attunement: "shortcut:data" },
        { user: admin, attunement: "shortcut" },
      ])
    end

    it "executes the correct values" do
      expect_attunements(admin, :webhook, { travel: "home" }, [])
      expect_attunements(admin, :incant, "Do things", [])
      expect_attunements(admin, :incant, "Do the", [])
      expect_attunements(admin, :incant, "add checkup", [])
      expect_attunements(admin, :incant, "checkup do", [])
      expect_attunements(admin, :incant, "Set the house 72 degrees", [])
      expect_attunements(admin, :incant, "is the garage open", [
        "incant:OR(/is the garage (open|closed)/ /check garage/)",
      ])
      expect_attunements(admin, :incant, "check garage", [
        "incant:OR(/is the garage (open|closed)/ /check garage/)",
      ])
      expect_attunements(other_user, :travel, { action: "Arrive", location: "Home" }, [
        "travel",
      ])
      expect_attunements(admin, :shortcut, { shortcut: { data: { something: {} } } }, [
        "shortcut",
        "shortcut:data",
      ])
      expect_attunements(admin, :shortcut, { shortcut: { data: { something: [] } } }, [
        "shortcut",
        "shortcut:data",
      ])
      expect_attunements(admin, :shortcut, { shortcut: [{ data: nil }] }, [
        "shortcut",
        "shortcut:data",
      ])
      expect_attunements(admin, :travel, { whatever: "home" }, [
        "travel",
        "travel:home",
      ])
      expect_attunements(admin, :travel, { action: "Arrive", location: "Delton", arrived: "Delton" }, [
        "travel",
        "travel:arrive",
        "travel:arrive:!home",
      ])
      expect_attunements(admin, :travel, { action: :depart, location: "Delton" }, [
        "travel",
        "travel:depart",
      ])
      expect_attunements(admin, :travel, { location: "Home", action: "departed", departed: "Home" }, [
        "travel",
        "travel:depart",
        "travel:depart:home",
        "travel:home",
      ])
      expect_attunements(admin, :travel, { arrived: "Home" }, [
        "travel",
        "travel:arrive",
        "travel:arrive:home",
        "travel:home",
        # "travel:arrive:!home", # -- This should NOT be present!
      ])
      expect_attunements(admin, :event, { name: "drink" }, [
        "event:/food|drink|snack|treat|alcohol/",
        "event:name:ANY(food soda drink alcohol treat snack)",
      ])
      expect_attunements(admin, :event, { name: "drink", notes: "Fireball" }, [
        "event:/food|drink|snack|treat|alcohol/",
        "event:name:ANY(food soda drink alcohol treat snack)",
        "event:note:/(?<text>.*?)(((?<cals>d+) ?cals?))?/",
      ])
      expect_attunements(admin, :event, { name: "Wordle", notes: "food" }, [
        "event:/food|drink|snack|treat|alcohol/",
        "event:note:/(?<text>.*?)(((?<cals>d+) ?cals?))?/",
      ])
      expect_attunements(admin, :event, { name: "soda" }, [
        "event:name:ANY(food soda drink alcohol treat snack)",
      ])
      expect_attunements(admin, :email, { from: "shipping@amazon.com", to: "rocco@ardesian.com", subject: "Your item has been Delivered!", text_body: "We delivered your Awesome Socks today!" }, [
        "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)",
        "email:from:amazon subject:deliver",
        "email:body:\"awesome socks\"",
      ])
      expect_attunements(admin, :email, { from: "shipping@amazon.com", to: "rocco@ardesian.com", subject: "Your item is now arriving tomorrow" }, [
        "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)",
      ])
      expect_attunements(admin, :email, { from: "shipping@amazon.com", to: "rocco@ardesian.com", subject: "Your item has been lost" }, [
        "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)",
      ])
      expect_attunements(admin, :email, { from: "shipping@amazon.com", to: "rocco@ardesian.com", subject: "Your item is delayed" }, [
        "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)",
      ])
      expect_attunements(admin, :email, { from: "shipping@amazon.com", to: "rocco@ardesian.com", subject: "Your item has been Delivered!", text_body: "We delivered your Awesome Pants today!" }, [
        "email:from:amazon subject:deliver",
        "email:from:amazon subject:ANY(\"has been\" \"is now\" delayed)",
      ])
      expect_attunements(admin, :incant, "Open the garage", [
        "incant:/(?<direction>open|close|toggle)( (?:the|my))? garage/",
      ])
      expect_attunements(admin, :incant, "Set the house 72 degrees this matters more", [
        "incant:/Set the house( to)? (?<temp>\\d+)( degrees?) ?(this|that|other) ?(this|matters)?.*?/",
      ])
      expect_attunements(admin, :incant, "Do the things", [
        "incant:\"Do the things\"",
      ])
      expect_attunements(admin, :incant, "Do the things twice", [
        "incant:\"Do the things\"",
      ])
      expect_attunements(admin, :incant, " checkup  ", [
        "incant:~/^Checkup$/",
        "incant:ANY(~/^Checkup$/ ~/^Result$/)",
      ])
      expect_attunements(admin, :incant, "result", [
        "incant:ANY(~/^Checkup$/ ~/^Result$/)",
      ])
    end
  end

  context "with a multi-field sensor attunement" do
    let(:attunement) { "hass-sensor:location:doorbell type:rang rang:true" }
    let(:payload) {
      {
        device_name: "Doorbell",
        entity_id:   "binary_sensor.doorbell_visitor",
        type:        "rang",
        subject:     "visitor",
        rang:        true,
        location:    "doorbell",
      }
    }

    before { @spells = Spell.create([{ user: admin, attunement: attunement }]) }

    it "matches only when every field, boolean included, matches" do
      expect_attunements(admin, :"hass-sensor", payload, [attunement])
      expect_attunements(admin, :"hass-sensor", payload.merge(rang: false), [])
      expect_attunements(admin, :"hass-sensor", payload.merge(location: "garage"), [])
      expect_attunements(admin, :"hass-sensor", payload.merge(type: "motion"), [])
    end
  end

  context "Tokenizing::InvokeData.parse" do
    it "strips surrounding quotes from colon-separated values" do
      result = Tokenizing::InvokeData.parse('person:chelsea:"-15.20"')
      expect(result).to eq({ person: { chelsea: "-15.20" } })
    end

    it "parses space-separated key:\"value\" pairs as a flat hash" do
      result = Tokenizing::InvokeData.parse('name:"Refill Item" notes:"Ice Water"')
      expect(result).to eq({ name: "Refill Item", notes: "Ice Water" })
    end

    it "parses unquoted space-separated key:value pairs" do
      result = Tokenizing::InvokeData.parse("a:b c:d")
      expect(result).to eq({ a: "b", c: "d" })
    end

    it "leaves single-chain colon syntax intact when there are no top-level spaces" do
      expect(Tokenizing::InvokeData.parse("a:b:c")).to eq({ a: { b: "c" } })
    end

    it "does NOT split words that aren't key:value pairs" do
      expect(Tokenizing::InvokeData.parse("chelsea withdraw 180")).to eq({ data: "chelsea withdraw 180" })
      expect(Tokenizing::InvokeData.parse('command:Remind me to "x"')).to eq({ command: 'Remind me to "x"' })
    end

    it "passes through hashes untouched" do
      expect(Tokenizing::InvokeData.parse({ name: "x", notes: "y" })).to eq({ name: "x", notes: "y" })
    end
  end

  context "with hyphenated scopes" do
    let!(:spells) {
      Spell.create([
        { user: admin, attunement: "hass-button" },
        { user: admin, attunement: 'hass-button:entity_id:"sensor.shortcut_button_1"' },
        { user: admin, attunement: "hass-button:type:long_press" },
      ])
    }

    let(:scope) { "hass-button" }
    let(:invoke_data) {
      {
        button_id:   "8f78df4c09395edf6060cae7c22df356",
        type:        "button1_long_press",
        entity_id:   "sensor.shortcut_button_1",
        device_name: "Action Button 1",
      }
    }

    def matching_attunements(scope, data)
      serialized = Tokenizing::InvokeData.serialize(data, use_global_id: false)
      admin.spells.by_attunement(scope).select { |spell|
        spell.attunement_match?(scope) { |sub|
          next true if sub == scope

          Tokenizing::Matcher.new(sub, { scope => serialized }).match?
        }
      }.map(&:attunement)
    end

    it "finds the spells by the hyphenated scope and matches the applicable attunements" do
      expect(admin.spells.by_attunement(scope).pluck(:attunement)).to match_array(spells.map(&:attunement))
      expect(matching_attunements(scope, invoke_data)).to contain_exactly("hass-button", 'hass-button:entity_id:"sensor.shortcut_button_1"', "hass-button:type:long_press")

      other_data = invoke_data.merge(entity_id: "sensor.shortcut_button_2", type: "button2_short_press")
      expect(matching_attunements(scope, other_data)).to contain_exactly("hass-button")
    end
  end

  context "with regex named captures" do
    let(:log_attunement) { 'incant:/^log(?: log)?(?:\s+(?<title>\w+)(?:-)?)(?:\s+(?<notes>.*?))?(?:\s+\((?<calories>(\d+))\))?(?:\s+\{(?<data>.*?)\})?$/' }

    def match_with_captures(attunement, scope, data)
      serialized = Tokenizing::InvokeData.serialize(Tokenizing::InvokeData.parse(data, as: admin), use_global_id: false)
      matcher = Tokenizing::Matcher.new(attunement, { scope => serialized })
      [matcher.match?, matcher.match_data[:named_captures]]
    end

    it "exposes the regex's named captures" do
      [
        [log_attunement, "log drink Mtn dew",       { title: "drink", notes: "Mtn dew" }],
        [log_attunement, "log drink Mtn dew (170)", { title: "drink", notes: "Mtn dew", calories: "170" }],
        [log_attunement, "log food",                { title: "food", notes: nil }],
        ["incant:/(?<direction>open|close|toggle)( (?:the|my))? garage/", "Open the garage", { direction: "Open" }],
      ].each { |attunement, words, expected|
        matched, captures = match_with_captures(attunement, :incant, words)
        expect(matched).to be(true), words
        expected.each { |key, value| expect(captures[key].presence).to eq(value), "#{words} #{key}" }
      }
    end
  end
end
