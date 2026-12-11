require "rails_helper"

# Lookout = condition-based reminder. LookoutMatcher is called from the
# single ::Arcana::Casting.invoke chokepoint for every invocation the platform
# fires, matches active lookouts for the user against the payload, and
# delivers through Familiar::CompanionDelivery.
RSpec.describe Familiar::LookoutMatcher do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    # Stub the delivery layer: the real prompt path spawns a Mac round-trip
    # thread, which deadlocks against transactional fixtures. LookoutMatcher's
    # own contract is "which lookout fires + how state advances"; delivery is
    # CompanionDelivery's concern (covered via the reminder path).
    captured = seeds
    written  = lines
    allow(Familiar::CompanionDelivery).to receive(:deliver_prompt) { |**kwargs| captured << kwargs[:seed] }
    allow(Familiar::CompanionDelivery).to receive(:deliver_plain) { |**kwargs| written << kwargs[:text] }
  end

  # What each fired lookout actually handed Familiar to compose from.
  let(:seeds) { [] }

  # And what went out with no model in the loop at all - the repeating form,
  # which is delivered as written rather than composed.
  let(:lines) { [] }

  def make_lookout(attrs = {})
    Lookout.create!({
      user:          user,
      conversation:  convo,
      kind:          "prompt",
      body:          "floss",
      invoked_scope: "chore_completion",
      attunement:    "chore_completion:action::completed chore_name::\"Brush Teeth\"",
    }.merge(attrs))
  end

  describe "#matches?" do
    it "requires every term, case-insensitive, indifferent keys" do
      w = make_lookout
      expect(w.matches?("action" => "completed", "chore_name" => "Brush Teeth")).to be(true)
      expect(w.matches?(action: "completed", chore_name: "brush teeth")).to be(true)
      expect(w.matches?("action" => "completed", "chore_name" => "Dishes")).to be(false)
      expect(w.matches?("action" => "uncompleted", "chore_name" => "Brush Teeth")).to be(false)
    end

    it "treats a bare scope as 'any payload' (deploy)" do
      w = make_lookout(invoked_scope: "deploy", attunement: "deploy")
      expect(w.matches?("sha" => "abc123")).to be(true)
    end
  end

  # A finished deploy arrives as a `monitor` broadcast (or the bare `deploy`
  # scope), and either has to reach a deploy lookout.
  describe "the deploy signal" do
    let!(:lookout) { make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "let you know the deploy finished") }

    it "fires a deploy lookout off the monitor broadcast that actually carries it" do
      described_class.dispatch(user, :monitor, { channel: "deploy:success", sha: "abc123" })

      expect(lookout.reload.fired_at).to be_present
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt)
    end

    it "also accepts the status riding in the payload instead of the channel" do
      described_class.dispatch(user, :monitor, { channel: "deploy", status: "success", sha: "abc" })

      expect(lookout.reload.fired_at).to be_present
    end

    it "fires on a deploy that failed" do
      described_class.dispatch(user, :monitor, { channel: "deploy:failed", sha: "def456" })

      expect(lookout.reload.fired_at).to be_present
    end

    it "does not fire on a deploy that has only started" do
      described_class.dispatch(user, :monitor, { channel: "deploy:start" })
      described_class.dispatch(user, :monitor, { channel: "deploy", status: "running" })

      expect(lookout.reload.fired_at).to be_nil
    end

    # The payloads that actually reach LookoutMatcher in production.
    describe "the payloads a real deploy sends" do
      # The `startup` Spell's signal: a bare `deploy` key, no id, channel or sha.
      it "fires on the bare success the startup spell emits" do
        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lookout.reload.fired_at).to be_present
        expect(seeds.last).to include("finished successfully")
      end

      it "fires on the workflow's failure hook (id + deploy keys)" do
        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed", sha: "abc123" })

        expect(lookout.reload.fired_at).to be_present
        expect(seeds.last).to include("FAILED")
      end

      it "fires on the finish hook, which arrives on the deploy scope directly" do
        described_class.dispatch(
          user, :deploy,
          { id: "deploy", deploy: "finished", sha: "abc123", message: "Fix the thing" },
        )

        expect(lookout.reload.fired_at).to be_present
        expect(seeds.last).to include("finished successfully").and include("Fix the thing")
      end

      it "stays quiet on the start hook" do
        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "start", sha: "abc123" })

        expect(lookout.reload.fired_at).to be_nil
      end
    end

    it "tells Familiar WHICH outcome it was, so the message can differ" do
      described_class.dispatch(user, :monitor, { channel: "deploy", status: "failed", sha: "abc1234def" })

      seed = seeds.last
      expect(seed).to include("FAILED")
      expect(seed).to include("abc1234") # short sha, for finding it later
      expect(seed).to include(lookout.body)
    end

    # "Ping me on EVERY deploy" — the standing form.
    it "keeps a repeating deploy lookout alive across deploys, either outcome" do
      repeating = make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy's done", one_shot: false)

      described_class.dispatch(user, :monitor, { channel: "deploy:success" })
      # Far enough apart to be two deploys rather than one deploy talking twice.
      travel(10.minutes) { described_class.dispatch(user, :monitor, { channel: "deploy:failed" }) }

      repeating.reload
      expect(repeating.fired_at).to be_nil # never goes terminal
      expect(repeating.last_fired_at).to be_present
      expect(lines).to include(a_string_including("finished successfully"))
      expect(lines).to include(a_string_including("FAILED"))
    end

    # The signal that wins the race (`startup`) carries no sha or message, so
    # they are read off the in-flight Deploy ActionEvent the workflow created
    # at deploy=start.
    describe "the commit behind the deploy" do
      let!(:lookout) { make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy news", one_shot: false) }

      def deploy_event!(**data)
        ActionEvent.create!(
          user: user, name: "Deploy",
          data: { "sha" => "1a5f8fbb5621d474", "message" => "custom charts", "author" => "Rocco" }.merge(data),
        )
      end

      it "fills them in from the in-flight deploy when the signal has none" do
        deploy_event!

        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lines.last).to include("1a5f8fb").and(include("custom charts"))
      end

      it "keeps what the signal carried rather than overwriting it" do
        deploy_event!(sha: "0000000deadbeef", message: "an older deploy")

        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed", sha: "abc1234", message: "the real one" })

        expect(lines.last).to include("abc1234").and(include("the real one"))
        expect(lines.last).not_to include("0000000")
      end

      # A restart long after the last deploy isn't that deploy, and stamping
      # its sha on would be worse than saying nothing.
      it "leaves a stale deploy alone" do
        deploy_event!.update!(created_at: 2.hours.ago)

        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lines.last).not_to include("1a5f8fb")
      end

      # An empty string is TRUTHY in Liquid, so passing sha through as "" would
      # render the branch and leave a dangling em dash on the end.
      it "still announces, with no trailing punctuation, when there's no deploy row to read" do
        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lines.last).to eq("🚀 Deploy finished successfully")
      end

      it "shortens the hash to the seven characters a commit is known by" do
        deploy_event!(sha: "1a5f8fbb5621d4749b5a0ac824b8db5fe1c70577")

        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lines.last).to include("1a5f8fb")
        expect(lines.last).not_to include("1a5f8fbb5")
      end

      it "does not go looking on a scope that isn't a deploy" do
        deploy_event!
        make_lookout(invoked_scope: "item", attunement: "item", body: "🔔 item news", one_shot: false)

        described_class.dispatch(user, :item, { "name" => "Milk" })

        expect(lines.last).not_to include("1a5f8fb")
      end
    end

    # `startup` reports success the moment Rails boots, before cap can fail.
    # The debounce collapses agreeing signals; a disagreeing one inside the
    # window has to get through, as a correction.
    describe "when the outcome changes after the first signal" do
      let!(:lookout) { make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy news", one_shot: false) }

      it "reports a failure that lands seconds after a premature success, as a correction" do
        described_class.dispatch(user, :monitor, { deploy: "success" })
        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed", sha: "1a5f8fbb" })

        expect(lines.length).to eq(2)
        expect(lines.last).to start_with("Correction — ").and include("FAILED")
      end

      it "does not call an ordinary later deploy a correction" do
        described_class.dispatch(user, :monitor, { deploy: "success" })
        travel(3.minutes) { described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed" }) }

        expect(lines.last).not_to include("Correction")
        expect(lines.last).to include("FAILED")
      end

      it "still collapses the same outcome arriving three times" do
        3.times { described_class.dispatch(user, :monitor, { deploy: "success" }) }

        expect(lines.length).to eq(1)
      end

      # Two real deploys minutes apart are two deploys, whatever they did.
      it "still reports the same outcome once the window has passed" do
        described_class.dispatch(user, :monitor, { deploy: "success" })
        travel(3.minutes) { described_class.dispatch(user, :monitor, { deploy: "success" }) }

        expect(lines.length).to eq(2)
      end

      it "does not then re-announce the failure it just corrected to" do
        described_class.dispatch(user, :monitor, { deploy: "success" })
        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed" })
        described_class.dispatch(user, :monitor, { id: "deploy", deploy: "failed" })

        expect(lines.length).to eq(2)
      end
    end

    # The finish hook and each Puma worker's `startup` all report one deploy;
    # only their closeness in time ties them together.
    describe "one deploy announcing itself more than once" do
      let!(:repeating) {
        make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy's done", one_shot: false)
      }

      # The enclosing one-shot would fire on the first signal and go terminal,
      # which is correct but makes the seed count here about two lookouts instead
      # of one. This block is only about the repeating one.
      before { lookout.update!(cancelled_at: Time.current) }

      it "notifies once, keeping the first signal, which is the one carrying the sha" do
        described_class.dispatch(user, :deploy, { id: "deploy", deploy: "finished", sha: "bc271e0" })
        described_class.dispatch(user, :monitor, { deploy: "success" })
        described_class.dispatch(user, :monitor, { deploy: "success" })

        expect(lines.length).to eq(1)
        expect(lines.last).to include("bc271e0")
      end

      it "fires again once the window has passed, so a real second deploy pings" do
        described_class.dispatch(user, :monitor, { deploy: "success" })
        travel(10.minutes) { described_class.dispatch(user, :monitor, { deploy: "success" }) }

        expect(lines.length).to eq(2)
      end

      # A chore done twice in a minute is two completions, and swallowing one
      # would lose a log entry. The window is deploy-only for that reason.
      it "leaves other scopes alone, where two in a row means two" do
        chores = make_lookout(one_shot: false)

        2.times {
          described_class.dispatch(user, "chore_completion", { "action" => "completed", "chore_name" => "Brush Teeth" })
        }

        expect(chores.reload.last_fired_at).to be_present
        expect(lines.length).to eq(2)
      end
    end

    it "leaves unrelated monitor channels alone" do
      described_class.dispatch(user, :monitor, { channel: "surveys", blip: 3 })

      expect(lookout.reload.fired_at).to be_nil
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
    end

    context "place (travel) matching" do
      let(:lookout) do
        make_lookout(
          invoked_scope: "travel",
          attunement:    "travel:action::arrived near(40.5 -111.9 165m)",
        )
      end

      it "matches by coordinate proximity even when the location NAME differs" do
        # Same physical spot, different contact name (Ketamine vs TMS at Serenity).
        payload = { "action" => "arrived", "location" => "Serenity Ketamine", "lat" => 40.5001, "lng" => -111.9002 }
        expect(lookout.matches?(payload)).to be(true)
      end

      it "does not match a genuinely different place" do
        payload = { "action" => "arrived", "location" => "Costco", "lat" => 40.7, "lng" => -111.7 }
        expect(lookout.matches?(payload)).to be(false)
      end

      it "still requires the action to line up" do
        payload = { "action" => "departed", "location" => "Serenity", "lat" => 40.5, "lng" => -111.9 }
        expect(lookout.matches?(payload)).to be(false)
      end

      it "never matches an invocation that carries no coordinates, excluded or not" do
        expect(lookout.matches?("action" => "arrived", "location" => "Serenity")).to be(false)

        elsewhere = make_lookout(invoked_scope: "travel", attunement: "travel:action::arrived -near(40.5 -111.9)")
        expect(elsewhere.matches?("action" => "arrived", "location" => "Costco")).to be(false)
      end

      it "matches anywhere but a place by excluding it" do
        elsewhere = make_lookout(invoked_scope: "travel", attunement: "travel:action::departed -near(40.5 -111.9 550m)")

        expect(elsewhere.matches?("action" => "departed", "lat" => 40.503, "lng" => -111.9)).to be(false)
        expect(elsewhere.matches?("action" => "departed", "lat" => 40.7, "lng" => -111.7)).to be(true)
        expect(elsewhere.matches?("action" => "arrived", "lat" => 40.7, "lng" => -111.7)).to be(false)
      end

      it "names a contact without coordinates by its location" do
        name_lookout = make_lookout(invoked_scope: "travel", attunement: "travel:action::arrived location::Costco")
        expect(name_lookout.matches?("action" => "arrived", "location" => "costco")).to be(true)
        expect(name_lookout.matches?("action" => "arrived", "location" => "Target")).to be(false)
      end
    end
  end

  # A lookout that fires over and over is a feed: it goes out as written, with
  # what changed appended, and no model turn.
  describe "a repeating lookout" do
    let!(:feed) {
      make_lookout(
        invoked_scope: "item",
        attunement:    "item:action::added",
        body:          "🔔 Claude list got a new item in Ocs-Backend.",
        one_shot:      false,
      )
    }

    it "goes out as written, with no model turn behind it, naming what changed" do
      described_class.dispatch(user, :item, { "action" => "added", "name" => "Fix the estimator" })

      expect(seeds).to be_empty
      expect(lines.last).to include("Claude list got a new item in Ocs-Backend", "Fix the estimator")
    end

    it "still reads cleanly when the invocation carries nothing to name" do
      described_class.dispatch(user, :item, { "action" => "added" })

      expect(lines.last).to eq("🔔 Claude list got a new item in Ocs-Backend.")
    end

    # The append is there to name what changed. An invocation whose name never
    # varies - every Whisper event is named "Whisper" - has already been named
    # by any sentence worth sending, and repeating it reads as a stray quote.
    it "doesn't repeat a detail the sentence already said" do
      described_class.dispatch(user, :item, { "action" => "added", "name" => "Ocs-Backend" })

      expect(lines.last).to eq("🔔 Claude list got a new item in Ocs-Backend.")
    end

    # Appending the detail is only what happens to a plain sentence. A body
    # with Liquid in it writes its own line - where the detail goes, what it's
    # been through on the way, and which of two things to say.
    describe "when the body is written as a template" do
      def announce(body, payload, scope: :event)
        make_lookout(invoked_scope: scope.to_s, attunement: scope.to_s, body: body, one_shot: false)
        described_class.dispatch(user, scope, payload)
        lines.last
      end

      it "puts what changed where they asked for it" do
        line = announce("🔔 {{ name }} landed on the Claude list", { "name" => "Fix the estimator" })

        expect(line).to eq("🔔 Fix the estimator landed on the Claude list")
      end

      it "reads any other key straight off the invocation" do
        line = announce("{{ name }} went on {{ list }}", { "name" => "Milk", "list" => "Groceries" })

        expect(line).to eq("Milk went on Groceries")
      end

      # The example that asked for filters in the first place: Claude's list
      # items arrive prefixed with the branch, ">main Permission".
      it "runs the filters, so the noise can be stripped off" do
        line = announce('{{ name | remove: ">" | strip }}', { "name" => ">main Permission" })

        expect(line).to eq("main Permission")
      end

      it "can branch on what the invocation said" do
        template = "{% if list == 'Groceries' %}🥕 {{ name }}{% else %}📥 {{ name }}{% endif %}"

        expect(announce(template, { "name" => "Milk", "list" => "Groceries" })).to eq("🥕 Milk")
      end

      # The shape remind_when's description hands out for every arrival and
      # departure, phone and car alike, on one lookout.
      describe "on a travel leg" do
        let(:template) {
          '{% if source == "tesla" %}🚗 Car{% else %}📱 Phone{% endif %}: ' \
            '{{ action | capitalize }} {% if action == "arrived" %}at {% endif %}{{ location }}'
        }
        let(:phone) { { "action" => "arrived", "location" => "Home", "source" => "phone" } }
        let(:car)   { { "action" => "departed", "location" => "Costco", "source" => "tesla" } }

        def travel_lookout(attunement)
          make_lookout(invoked_scope: "travel", attunement: attunement, body: template, one_shot: false)
        end

        it "names the phone arriving" do
          travel_lookout("travel source::OR(phone tesla)")
          described_class.dispatch(user, :travel, phone)

          expect(lines.last).to eq("📱 Phone: Arrived at Home")
        end

        # The car reports on its own scope, and a lookout naming it hears that.
        it "names the car leaving" do
          travel_lookout("travel source::OR(phone tesla)")
          described_class.bust_scope_cache!
          described_class.dispatch(user, :tesla_travel, car)

          expect(lines.last).to eq("🚗 Car: Departed Costco")
        end

        it "posts a banner lookout as a notice, led by its glyph, instead of a message" do
          lookout = make_lookout(
            invoked_scope: "travel", attunement: "travel source::OR(phone tesla)",
            body: template, one_shot: false, metadata: { "banner" => true }
          )

          expect { described_class.dispatch(user, :travel, phone) }.not_to(change { lines.length })
          notice = convo.messages.last
          expect(notice.body).to eq("Phone: Arrived at Home")
          expect(notice.metadata).to include("kind" => "familiar_notice", "icon" => "📱", "lookout_id" => lookout.id)
        end

        it "keeps the car out of a lookout that only names the phone" do
          travel_lookout("travel source::phone")
          described_class.bust_scope_cache!

          expect { described_class.dispatch(user, :tesla_travel, car) }.not_to(change { lines.length })
        end

        # Arriving somewhere is the PERSON getting there; the car pulling in
        # without them is not that.
        it "keeps the car out of an ordinary arrival lookout" do
          travel_lookout("travel:action::arrived")
          described_class.bust_scope_cache!

          expect { described_class.dispatch(user, :tesla_travel, car.merge("action" => "arrived")) }
            .not_to(change { lines.length })
        end
      end

      it "reaches the base context every template gets" do
        line = announce("{{ familiar }} saw {{ name }} on {{ weekday }}", { "name" => "a thing" })

        expect(line).to match(/\A#{convo.familiar_name} saw a thing on \w+day\z/)
      end

      it "leaves a blank rather than raw markup when the invocation lacks the key" do
        line = announce("{{ name }} went on {{ list }}", { "name" => "Milk" })

        expect(line).to eq("Milk went on")
      end

      # A template that can't render still has to produce a notification - the
      # person is waiting on a doorbell, and silence is the one bad outcome.
      it "falls back to the raw body rather than saying nothing" do
        line = announce("{% nonsense %}🔔 something happened", { "name" => "x" })

        expect(line).to include("something happened")
      end
    end

    it "keeps composing the one-shot kind, which fires once and is worth a turn" do
      one_off = make_lookout(invoked_scope: "item", attunement: "item:action::added", body: "grab the thing")

      described_class.dispatch(user, :item, { "action" => "added", "name" => "whatever" })

      expect(one_off.reload.fired_at).to be_present
      expect(seeds).to include("grab the thing")
    end

    it "builds the deploy line from the outcome rather than the stored body" do
      make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "Ping me when a deploy finishes.", one_shot: false)

      described_class.dispatch(user, :deploy, { deploy: "failed", sha: "bc271e0abc", message: "relay fixes" })

      expect(lines.last).to include("Deploy FAILED", "bc271e0", "relay fixes")
      expect(lines.last).not_to include("Ping me when")
    end

    # The one place a glyph is doing real work: which outcome it was, legible
    # before you've read a word of it.
    it "marks the two deploy outcomes apart at a glance" do
      make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy's done", one_shot: false)

      described_class.dispatch(user, :deploy, { deploy: "finished" })
      travel(10.minutes) { described_class.dispatch(user, :deploy, { deploy: "failed" }) }

      expect(lines.first).to start_with("🚀")
      expect(lines.last).to start_with("❌")
    end
  end

  describe ".dispatch" do
    it "fires a matching one-shot lookout, seeds an in-character turn, marks it terminal" do
      w = make_lookout
      described_class.dispatch(user, "chore_completion", { "action" => "completed", "chore_name" => "Brush Teeth" })

      expect(w.reload.fired_at).to be_present
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt).with(
        hash_including(seed: "floss", metadata: hash_including(source: "lookout", lookout_id: w.id)),
      )
    end

    it "does not fire a non-matching lookout" do
      w = make_lookout
      described_class.dispatch(user, "chore_completion", { "action" => "completed", "chore_name" => "Dishes" })
      expect(w.reload.fired_at).to be_nil
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
    end

    it "keeps a repeat lookout active after firing (last_fired_at only)" do
      w = make_lookout(one_shot: false)
      described_class.dispatch(user, "chore_completion", { "action" => "completed", "chore_name" => "Brush Teeth" })

      w.reload
      expect(w.fired_at).to be_nil
      expect(w.last_fired_at).to be_present
      expect(Lookout.active.where(id: w.id)).to exist
    end

    # This runs for EVERY invocation the platform fires, including tesla telemetry,
    # so a scope nobody is watching has to cost nothing. The watched set is
    # cached; what must never happen is a per-user lookout query for a scope no
    # lookout names.
    it "bails on an unwatched scope without looking up anyone's lookouts" do
      make_lookout
      allow(described_class).to receive(:lookout_scopes).and_return(["chore_completion"])

      expect(Lookout).not_to receive(:active)
      described_class.dispatch(user, "monitor", { "channel" => "uptime" })
    end

    # A custom attunement can name any scope, so the bail set is derived from the
    # lookouts that exist rather than a fixed list - and a new lookout on a scope
    # nobody was watching has to take effect now, not when the TTL rolls over.
    it "picks up a scope the moment a lookout names it" do
      expect(described_class.lookout_scopes).not_to include("item")

      Lookout.create!(
        user: user, conversation: convo, body: "milk landed",
        invoked_scope: "item", attunement: "item:action:added",
      )

      expect(described_class.lookout_scopes).to include("item")
    end

    # The real bug: chore/event invocations arrive as the RECORD itself
    # (with_arcana_attrs returns self, InvokeData passes ApplicationRecords
    # through). The old `raw.is_a?(Hash) ? raw : {}` flattened every such
    # payload to {}, so NO chore/event lookout ever matched — silently.
    it "matches a record-shaped payload (chore completion, not a Hash)" do
      w = make_lookout
      # Faithful stand-in for a Castable record: DB columns via #attributes,
      # derived arcana attrs via #cast_attrs (chore_name lives only here).
      record = Struct.new(:attributes, :cast_attrs).new(
        { "chore_id" => 42 },
        { action: :completed, chore_name: "Brush Teeth" },
      )
      described_class.dispatch(user, "chore_completion", record)

      expect(w.reload.fired_at).to be_present
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt)
    end
  end

  describe "wired into ::Arcana::Casting.invoke" do
    it "fires a deploy lookout through the real invocation chokepoint" do
      w = make_lookout(invoked_scope: "deploy", attunement: "deploy", body: "deploy's live")
      ::Arcana::Casting.invoke(user, :deploy, { "id" => "deploy", "deploy" => "finished", "sha" => "abc" })
      expect(w.reload.fired_at).to be_present
    end
  end
end
