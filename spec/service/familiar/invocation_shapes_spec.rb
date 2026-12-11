require "rails_helper"

RSpec.describe Familiar::InvocationShapes do
  # Learning what an invocation payload really looks like, off the live bus.
  #
  # The gap this closes: `remind_when` takes an attunement like `item:section:Garage`,
  # and nothing told the model whether `section` is even a key on an `item`
  # payload. An attunement naming a field that doesn't exist matches nothing and
  # fires never — indistinguishable from a condition that simply hasn't happened.
  describe "the shape of a payload" do
    let(:user) { User.me }

    before do
      InvocationShape.delete_all
      Rails.cache.clear
    end

    describe ".observe" do
      it "records the dotted key paths of a nested payload" do
        described_class.observe(user, :item, {
          "id" => 4, "name" => "Milk", "list" => { "id" => 9, "name" => "Shopping" }
        })

        row = InvocationShape.find_by(user_id: user.id, scope: "item")
        expect(row.keys).to include("id", "name", "list.id", "list.name")
      end

      # The payload is the person's actual life — event notes, list items, message
      # bodies. None of it is needed to answer "what fields does this have".
      it "keeps types and never the values" do
        described_class.observe(user, :event, {
          "name" => "Coffee", "notes" => "the good stuff", "streak_length" => 4, "timestamp" => Time.current
        })

        row = InvocationShape.find_by(user_id: user.id, scope: "event")
        expect(row.sample).to eq(
          "name" => "string", "notes" => "string", "streak_length" => "number", "timestamp" => "time",
        )
        expect(row.sample.to_s).not_to include("Coffee")
        expect(row.sample.to_s).not_to include("the good stuff")
        expect(row.keys.to_s).not_to include("Coffee")
      end

      # `item:action::added` is the commonest lookout there is, and `action` is not
      # a column — it rides in the Castable overlay.
      it "picks up the Castable overlay, which is what attunements actually filter on" do
        item = ListItem.new(id: 1, name: "Milk")
        described_class.observe(user, :item, item.with_arcana_attrs(action: :added))

        expect(InvocationShape.find_by(user_id: user.id, scope: "item").keys).to include("action")
      end

      it "unions fields across firings, so an optional key isn't lost" do
        described_class.observe(user, :event, { "name" => "Coffee", "notes" => "x" })
        Rails.cache.clear
        described_class.observe(user, :event, { "name" => "Tea", "streak_length" => 2 })

        row = InvocationShape.find_by(user_id: user.id, scope: "event")
        expect(row.keys).to include("name", "notes", "streak_length")
        expect(row.seen_count).to eq(2)
      end

      # ::Arcana::Casting.invoke is synchronous on the request thread and some scopes
      # fire hundreds of times a day. The cache guard normally absorbs this, but
      # test runs :null_store — so the no-op has to hold without it, which is the
      # property actually worth pinning.
      it "stops writing once the shape stops changing" do
        5.times { described_class.observe(user, :event, { "name" => "Coffee" }) }

        expect(InvocationShape.find_by(user_id: user.id, scope: "event").seen_count).to eq(1)
      end

      it "writes again when the shape has gone stale, so a changed payload is picked up" do
        described_class.observe(user, :event, { "name" => "Coffee" })
        InvocationShape.find_by(user_id: user.id, scope: "event")
          .update!(last_seen_at: (described_class::WRITE_EVERY + 1.hour).ago)

        described_class.observe(user, :event, { "name" => "Coffee" })

        expect(InvocationShape.find_by(user_id: user.id, scope: "event").seen_count).to eq(2)
      end

      it "skips scopes with no stable shape" do
        described_class.observe(user, :command, { "words" => "turn on the lights" })
        described_class.observe(user, :broadcast, { "text" => "hi" })

        expect(InvocationShape.count).to eq(0)
      end

      it "swallows its own failures rather than breaking the invocation that fired it" do
        allow(InvocationShape).to receive(:find_or_initialize_by).and_raise(ActiveRecord::StatementInvalid, "nope")

        expect { described_class.observe(user, :event, { "name" => "Coffee" }) }.not_to raise_error
      end

      # Nesting past the limit is recorded as one `object` rather than dropped.
      # Dropping it would lose the fact that the key exists, and a payload that is
      # only deep would produce no row at all — which reads downstream as "this
      # scope has never fired".
      it "flattens only so far, and marks the rest rather than losing it" do
        described_class.observe(user, :event, { "a" => { "b" => { "c" => { "d" => { "e" => 1 } } } } })

        row = InvocationShape.find_by(user_id: user.id, scope: "event")
        expect(row.keys.map { |k| k.count(".") }.max).to be <= described_class::MAX_DEPTH
        expect(row.sample["a.b.c.d"]).to eq("object")
      end
    end

    describe ".for_user" do
      it "reports fields with their types so a type mismatch is visible" do
        described_class.observe(user, :chore, { "name" => "Dishes", "marked_due_at" => Time.current, "one_off" => false })

        entry = described_class.for_user(user).find { |e| e[:scope] == "chore" }
        expect(entry[:fields]).to include("marked_due_at (time)")
        # A key with a knowable set keeps its TYPE and gains the values. Losing
        # the type would lose the boolean warning above; losing the values would
        # be back to an attunement filtering on something that never occurs.
        expect(entry[:fields]).to include("name (string: Dishes)", "one_off (boolean: false)")
      end

      it "is empty for someone whose bus has never fired" do
        expect(described_class.for_user(create(:user))).to be_empty
      end

      # The reader of this list is about to write an attunement with it, and an
      # attunement separates keys with colons. A dotted path copied out of here
      # becomes one key by that name and matches nothing.
      it "writes nested paths the way an attunement takes them" do
        described_class.observe(user, :item, { "action" => "added", "list" => { "name" => "Claude" } })

        fields = described_class.for_user(user).find { |e| e[:scope] == "item" }[:fields]
        expect(fields).to include("list:name (string: Claude)")
        expect(fields.grep(/\./)).to be_empty
      end
    end

    describe "on the bus" do
      it "records a shape as a side effect of a real invocation" do
        allow(Familiar::LookoutMatcher).to receive(:dispatch)
        allow(TerminalLookout).to receive(:dispatch)

        ::Arcana::Casting.invoke(user, :event, { "name" => "Coffee", "notes" => "hot" })

        expect(InvocationShape.find_by(user_id: user.id, scope: "event").keys).to include("name", "notes")
      end
    end

    describe "the context section" do
      it "reaches the model through get_context, gated with the rest of Arcana" do
        described_class.observe(user, :item, { "name" => "Milk", "list" => { "name" => "Shopping" } })
        convo = user.conversations.create!(mode: :familiar, last_message_at: Time.current)

        section = Familiar::Context.full(user, convo)[:invocation_shapes]

        expect(section.find { |e| e[:scope] == "item" }[:fields]).to include("list:name (string: Shopping)")
      end
    end
  end

  # Which VALUES an invocation key actually takes, so an attunement filtering on a value
  # that never occurs (`laundry:action:stop` when laundry only ever starts) is
  # refused instead of sitting silent.
  describe "the values a key takes" do
    let(:user) { create(:user) }

    before { Rails.cache.clear }

    def observe(scope, payload)
      Rails.cache.delete("familiar:shape:#{user.id}:#{scope}")
      described_class.observe(user, scope, payload)
    end

    def values_for(scope)
      InvocationShape.find_by(user_id: user.id, scope: scope).observed_values
    end

    describe "learning them" do
      it "remembers the values a discriminator key fires with" do
        observe("hass-trigger", { "device_name" => "Washer", "type" => "stop" })
        observe("hass-trigger", { "device_name" => "Dryer", "type" => "start" })

        expect(values_for("hass-trigger")["device_name"]).to eq(%w[Dryer Washer])
        expect(values_for("hass-trigger")["type"]).to eq(%w[start stop])
      end

      it "keeps booleans, which read as strings in an attunement" do
        observe("hass-sensor", { "detected" => true })

        expect(values_for("hass-sensor")["detected"]).to eq(["true"])
      end

      it "leaves ids, timestamps and prose alone" do
        observe("event", { "id" => 44, "timestamp" => Time.current, "action" => "added", "note" => "ok", "body" => "hi" })

        expect(values_for("event").keys).to eq(["action"])
      end

      it "retires a key that turns out to be data rather than an enum, for good" do
        (described_class::MAX_VALUES + 2).times { |i| observe("item", { "name" => "thing #{i}" }) }
        expect(values_for("item")["name"]).to eq(described_class::MANY)

        observe("item", { "name" => "one more" })
        expect(values_for("item")["name"]).to eq(described_class::MANY)
      end

      it "reaches values nested inside the payload" do
        observe("item", { "list" => { "name" => "Claude" } })

        expect(values_for("item")["list.name"]).to eq(["Claude"])
      end
    end

    describe "reading them back" do
      it "reports a closed set, and nothing for a key it can't vouch for" do
        observe("laundry", { "action" => "start" })

        expect(described_class.known_values(user, "laundry", "action")).to eq(["start"])
        expect(described_class.known_values(user, "laundry", "nonsense")).to be_nil
        expect(described_class.known_values(user, "never-fired", "action")).to be_nil
      end

      it "has no opinion on a key that outgrew being an enum" do
        (described_class::MAX_VALUES + 2).times { |i| observe("item", { "name" => "thing #{i}" }) }

        expect(described_class.known_values(user, "item", "name")).to be_nil
      end

      it "shows the real values alongside the field, for whoever is writing one" do
        observe("hass-trigger", { "device_name" => "Washer", "type" => "stop" })
        observe("hass-trigger", { "device_name" => "Dryer", "type" => "start" })

        fields = described_class.for_user(user).detect { |r| r[:scope] == "hass-trigger" }[:fields]

        expect(fields).to include("type (string: start | stop)")
        expect(fields).to include("device_name (string: Dryer | Washer)")
      end
    end

    describe "refusing an attunement that filters on a value that never occurs" do
      def gap(attunement)
        Familiar::AttunementTargets.missing(attunement, user: user)
      end

      before do
        observe("laundry", { "action" => "start" })
        observe("hass-trigger", { "device_name" => "Washer", "type" => "stop" })
        observe("hass-trigger", { "device_name" => "Dryer", "type" => "start" })
      end

      it "names the value that never occurs, in any term", :aggregate_failures do
        expect(gap("laundry:action:stop")).to include("start").and(include("stop"))
        expect(gap("hass-trigger:device_name::Dryer type::finished")).to include("finished")
        expect(gap("hass-trigger:device_name::Toaster type::stop")).to include("Toaster")
      end

      # Patterns and single-colon substring matches could be satisfied by
      # several values, and an unrecorded key can't be vouched for.
      it "allows values that occur, unknown keys, patterns and substrings", :aggregate_failures do
        [
          "laundry:action:start",
          "hass-trigger:device_name::Dryer type::stop",
          "hass-trigger:device_name::Washer type::stop",
          "hass-trigger:whatever::anything",
          "hass-trigger:device_name:/^Dry/",
          "hass-trigger:type:ANY(start stop)",
          "hass-trigger:device_name:Dry",
        ].each { |attunement| expect(gap(attunement)).to be_nil, attunement }
      end
    end

    # The whole point is that a wrong guess fails while somebody is still there to
    # be told, rather than looking set for a month.
    describe "setting the dryer alarm" do
      let!(:hass_spell) {
        Spell.create!(
          user: user, name: "Hass Triggers", attunement: "hass-trigger",
          code: "", enabled: true, familiar_enabled: true
        )
      }
      let!(:laundry_spell) {
        Spell.create!(
          user: user, name: "Do Laundry", attunement: "laundry:start",
          code: "", enabled: true, familiar_enabled: true
        )
      }
      let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
      let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

      before do
        allow(MonitorChannel).to receive(:broadcast_to)
        observe("laundry", { "action" => "start" })
        observe("hass-trigger", { "device_name" => "Dryer", "type" => "stop" })
        Rails.cache.delete("arcana:wired_scopes:#{user.id}")
      end

      def alarm(attunement)
        markers = [{
          talent_name: :alarm,
          payload:     {
            label:       "Dryer's done",
            when:        "custom",
            attunement:  attunement,
            when_phrase: "when the dryer stops",
          },
          span:        [0, 0],
        }]
        Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
      end

      it "refuses the guess that can't fire and takes the real one", :aggregate_failures do
        expect { alarm("laundry:action:stop") }.not_to change(Lookout, :count)
        expect { alarm("hass-trigger:device_name::Dryer type::stop") }.to change(Lookout, :count).by(1)
      end
    end
  end
end
