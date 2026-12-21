require "rails_helper"

# remind_when is an AUTO talent (like schedule_reminder): it runs on the spot,
# creates a Lookout, and drops an activity-receipt chip - no checklist.
RSpec.describe "remind_when talent" do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def run(payload)
    markers = [{ talent_name: :remind_when, payload: payload, span: [0, 0] }]
    Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
  end

  def chip
    convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
  end

  def confirm(payload, context=nil)
    talent = Familiar::Talents[:remind_when]
    normalized, = Familiar::Talents.validate_payload(talent, payload)
    talent[:confirm].call(normalized, context || Familiar::TalentContext.new(user, conversation: convo))
  end

  describe "chore lookouts" do
    it "creates a one-shot chore-condition lookout as an auto talent, with no checklist", :aggregate_failures do
      result = nil
      expect { result = run(text: "floss", when: "chore", target: "Brush Teeth") }.to change(Lookout, :count).by(1)

      expect(result[:action]).to be_nil
      expect(result[:auto_ran]).to be(true)
      expect(chip).to be_present

      w = Lookout.last
      expect(w.invoked_scope).to eq("chore_completion")
      expect(w.attunement).to eq("chore_completion:action::completed chore_name::\"Brush Teeth\"")
      expect(w.kind).to eq("prompt")
      expect(w.one_shot).to be(true)

      run(text: "floss", when: "chore", target: "Brush Teeth", repeat: true)
      expect(Lookout.last.one_shot).to be(false)
    end

    # `except` is the condition's own narrowing term, negated, so it works for
    # any condition that narrows by name - not only places.
    it "excludes a chore the same way it excludes a place", :aggregate_failures do
      run(text: "nice work", when: "chore", except: "Dishes")
      w = Lookout.last

      expect(w.attunement).to eq("chore_completion:action::completed -chore_name::Dishes")
      expect(w.matches?(action: "completed", chore_name: "Laundry")).to be(true)
      expect(w.matches?(action: "completed", chore_name: "dishes")).to be(false)
    end
  end

  it "builds a deploy lookout with an empty match, open-ended", :aggregate_failures do
    run(text: "the deploy's done", when: "deploy", repeat: true)
    w = Lookout.last

    expect(w.invoked_scope).to eq("deploy")
    expect(w.attunement).to eq("deploy")
    expect(w.expires_at).to be_nil
  end

  it "builds a lookout that trips when a call on the Mac ends, and not when one starts", :aggregate_failures do
    run(text: "you're off the call", when: "call")
    w = Lookout.last

    expect(w.invoked_scope).to eq("call")
    expect(w.matches?(action: "ended", app: "Chrome")).to be(true)
    expect(w.matches?(action: "started", app: "Chrome")).to be(false)
  end

  it "surfaces active lookouts in Familiar::Context", :aggregate_failures do
    run(text: "floss", when: "chore", target: "Brush Teeth")
    ctx = Familiar::Context.build(user, convo)

    expect(ctx[:active_lookouts].pluck(:body)).to include("floss")
    expect(ctx[:active_lookouts].first[:when]).to include("Brush Teeth")
  end

  # arrive/depart need a place; "any time my phone or the car arrives or
  # leaves" is the travel condition.
  describe "every arrival and departure, anywhere" do
    it "is one repeating lookout for the phone and the car, narrowable to one of them", :aggregate_failures do
      text = "{{ source }}: {{ action }} {{ location }}"
      run(text: text, when: "travel", repeat: true)

      lookout = Lookout.last
      expect([lookout.invoked_scope, lookout.attunement, lookout.body, lookout.one_shot]).to eq(["travel", "travel source::OR(phone tesla)", text, false])
      expect(confirm(text: "x", when: "travel", target: "the car")[:resolved][:attunement]).to eq("travel source::tesla")
      expect(confirm(text: "x", when: "travel", target: "phone")[:resolved][:attunement]).to eq("travel source::phone")
    end

    it "refuses a placeless depart, or a place on the travel condition", :aggregate_failures do
      expect { confirm(text: "x", when: "depart", repeat: true) }.to raise_error(/travel/)
      expect { confirm(text: "x", when: "travel", target: "Costco") }.to raise_error(RuntimeError)
    end

    it "posts as a banner when asked, but only in their own thread", :aggregate_failures do
      run(text: "{{ source }}: {{ action }}", when: "travel", repeat: true, banner: true)
      expect(Lookout.last).to be_banner

      ctx = Familiar::TalentContext.new(user, conversation: convo)
      allow(ctx).to receive(:resolve_household_user).and_return(create(:user))
      expect { confirm({ text: "x", when: "travel", banner: true, notify: "Chelsea" }, ctx) }.to raise_error(RuntimeError)
    end
  end

  # A lookout about "today" that nothing retires keeps pinging about a day that
  # is over.
  describe "a lookout bounded in time" do
    let(:zone) { ActiveSupport::TimeZone[user.timezone] }

    def expiry_for(phrase)
      run(
        text: "something landed", when: "custom", repeat: true,
        attunement: "item:action:added", when_phrase: "when something is added",
        expires: phrase
      )
      Lookout.last.expires_at.in_time_zone(zone)
    end

    it "stops at the end of today, tomorrow, a span of days, or a plain date", :aggregate_failures do
      today = Time.current.in_time_zone(zone).to_date

      ends = expiry_for("today")
      expect(ends.to_date).to eq(today)
      expect(ends.hour).to eq(23)
      expect(expiry_for("tomorrow").to_date).to eq(today + 1)
      expect(expiry_for("3 days").to_date).to eq(today + 3)
      expect(expiry_for("2 weeks").to_date).to eq(today + 14)
      expect(expiry_for((today + 5).iso8601).to_date).to eq(today + 5)
    end

    # Ignoring it would arm forever the one thing they asked to stop.
    it "refuses a phrase it can't read rather than dropping it" do
      expect { confirm(text: "x", when: "deploy", expires: "whenever-ish") }.to raise_error(RuntimeError)
    end
  end

  # A well-formed attunement on a list or section that doesn't exist could never
  # fire, and would sit there looking set.
  describe "an attunement pointed at something that isn't there" do
    def custom(attunement)
      confirm(text: "check it", when: :custom, attunement: attunement, when_phrase: "when it lands")
    end

    def list!(name)
      List.create!(name: name).tap { |list| UserList.create!(user: user, list: list, is_owner: true) }
    end

    it "refuses a list or section nobody has", :aggregate_failures do
      list!("Claude")

      expect { custom("item:action:added item:list:name:/^Daily front flower bed check$/") }.to raise_error(/Daily front flower bed check/)
      expect { custom("item:action:added item:section:name:/^Nowhere$/") }.to raise_error(/Nowhere/)
    end

    # A loose pattern is a pattern, not a name - several things could satisfy it.
    it "allows a list or section that exists, any case, an unanchored pattern, or no list at all", :aggregate_failures do
      Section.create!(list: list!("Claude"), name: "Ocs-Backend", color: "#888888")

      [
        "item:action:added item:list:name:/^Claude$/",
        "item:action:added item:list:name:/^claude$/",
        "item:action:added item:section:name:/^Ocs-Backend$/",
        "item:action:added item:list:name:/claude/i",
        "item:action:added",
      ].each do |attunement|
        expect { custom(attunement) }.not_to raise_error, attunement
      end
    end
  end

  describe "a place" do
    it "refuses a place it can't resolve, and asks instead of setting a name-only lookout" do
      allow_any_instance_of(AddressBook).to receive(:geocode).and_return(nil)

      expect { run(text: "grab my RX", when: "arrive", target: "the blorp") }.not_to(change(Lookout, :count))
      expect(chip.body).to include("the blorp")
    end

    it "resolves a general place by geocoding it" do
      allow_any_instance_of(AddressBook).to receive(:geocode).and_return([40.45, -111.77])

      expect { run(text: "grab my RX", when: "arrive", target: "the Plunge in Alpine") }.to change(Lookout, :count).by(1)
      expect(Lookout.last.attunement).to eq("travel:action::arrived near(40.45 -111.77 165m)")
    end

    # A same-named place geocoded across the country can never be arrived at;
    # the cap is AgendaTravelChain::Resolver::MAX_DRIVE_MILES.
    it "refuses coordinates beyond driving distance, and takes them within it", :aggregate_failures do
      allow_any_instance_of(AddressBook).to receive(:current_loc).and_return([40.48, -111.99])
      allow_any_instance_of(AddressBook).to receive(:geocode).and_return([39.9823212, -76.3560719])

      expect { run(text: "I like the strawberry lemonade", when: "arrive", target: "Slackwater") }.not_to(change(Lookout, :count))
      expect(chip.body).to include("Slackwater")

      allow_any_instance_of(AddressBook).to receive(:geocode).and_return([40.76, -111.89])
      expect { run(text: "I like the strawberry lemonade", when: "arrive", target: "Slackwater") }.to change(Lookout, :count).by(1)
      expect(Lookout.last.attunement).to eq("travel:action::arrived near(40.76 -111.89 165m)")
    end

    it "captures a known place's coordinates so matching survives a rename" do
      contact = user.contacts.create!(name: "Serenity")
      contact.addresses.create!(user: user, street: "123 Calm Way", lat: 40.5, lng: -111.9, primary: true)

      run(text: "grab my RX", when: "arrive", target: "serenity")

      expect(Lookout.last.attunement).to eq("travel:action::arrived near(40.5 -111.9 165m)")
    end

    # "TMS" is not a contact - it's how the appointment shows on the calendar,
    # and that event carries the real address. AgendaItem.create! fires the
    # agenda-travel chain, which geocodes, hence the stub.
    it "cross-matches a place name via the agenda" do
      allow_any_instance_of(AddressBook).to receive(:geocode).and_return([40.43, -111.88])
      contact = user.contacts.create!(name: "Serenity")
      contact.addresses.create!(user: user, street: "3300 N Triumph Blvd", lat: 40.43, lng: -111.88, primary: true)
      agenda = Agenda.create!(user: user, name: "Cal")
      AgendaItem.create!(
        agenda: agenda, name: "TMS", kind: :event, location: "3300 N Triumph Blvd",
        start_at: 1.hour.from_now, end_at: 2.hours.from_now
      )

      run(text: "grab your Loops", when: "arrive", target: "TMS")

      expect(Lookout.last.attunement).to eq("travel:action::arrived near(40.43 -111.88 165m)")
    end

    it "watches for leaving anywhere but home, even reported from up the street", :aggregate_failures do
      home = user.contacts.create!(name: "Home")
      home.addresses.create!(user: user, street: "1 Home St", lat: 40.4805, lng: -111.9982, primary: true)
      run(text: "Tell Chelsea I'm on the way home.", when: "depart", except: "home")
      lookout = Lookout.last

      expect(lookout.invoked_scope).to eq("travel")
      expect(lookout.attunement).to eq("travel:action::departed -near(40.4805 -111.9982 550m)")
      expect(lookout.matches?(action: "departed", lat: 40.48449, lng: -111.98563, location: "Herriman")).to be(true)
      expect(lookout.matches?(action: "departed", lat: 40.4805, lng: -111.9982, location: "Home")).to be(false)
      expect(lookout.matches?(action: "departed", lat: 40.4815, lng: -111.9960, location: "Herriman")).to be(false)
      expect(lookout.matches?(action: "arrived", lat: 40.48449, lng: -111.98563)).to be(false)
    end
  end

  # Every deploy lookout carries an empty match, so nothing in a request tells
  # two apart; the only place a duplicate can surface is at confirm time. Two
  # nudges for one condition are ordinary, so it warns and never refuses.
  describe "a lookout that's already listening for the same thing" do
    it "names the live one already set, but not a used-up one", :aggregate_failures do
      run(text: "let you know the deploy finished", when: "deploy")
      expect(confirm(text: "ping me on every deploy", when: "deploy", repeat: true)[:summary]).to include("let you know the deploy finished")

      Lookout.last.update!(fired_at: Time.current)
      expect(confirm(text: "ping me on every deploy", when: "deploy")[:summary]).not_to include("ALREADY")
    end

    it "flags a matching chore lookout but not a different one, and still sets the second", :aggregate_failures do
      run(text: "shower", when: "chore", target: "Brush Teeth")

      # A different condition can still be mentioned as just set, but not as a duplicate.
      expect(confirm(text: "stretch", when: "chore", target: "Shower")[:summary]).not_to include("ALREADY")
      expect(confirm(text: "do laundry", when: "chore", target: "Brush Teeth")[:summary]).to include("shower")
      expect { run(text: "do laundry", when: "chore", target: "Brush Teeth") }.to change(Lookout, :count).by(1)
    end
  end

  # A lookout that DOES something instead of saying something.
  #
  # The load-bearing property is that no model sits between the sensor and the
  # light: the spell is resolved when the lookout is SET, so firing it is an
  # invocation and a receipt, at 2am, with nothing to think about.
  describe "doing something instead of saying something" do
    # `hass-sensor` isn't in KNOWN_SCOPES; it's recognized because a real spell
    # is attuned to it. Mirrors how the house sensors actually work.
    let!(:sensor_spell) {
      Spell.create!(
        user: user, name: "Doggy Door Log", attunement: "hass-sensor:device_name::doggy_door",
        code: "", enabled: true, familiar_enabled: true
      )
    }
    let!(:quiet) {
      Spell.create!(
        user: user, name: "Whisper Quiet", attunement: "whisper-quiet", description: "Drops the volume",
        code: "", enabled: true, familiar_enabled: true
      )
    }

    before do
      allow(::Arcana).to receive(:invoke).and_return(true)
      Rails.cache.delete("arcana:wired_scopes:#{user.id}")
    end

    def doorbell(**extra)
      {
        text:        "quiet the house",
        when:        "custom",
        attunement:  "hass-sensor:device_name::doggy_door",
        when_phrase: "when the doggy door opens",
        **extra,
      }
    end

    describe "setting one" do
      it "makes an action lookout that names the spell and the delay" do
        expect { run(doorbell(run: "Whisper Quiet", delay: 10)) }.to change(Lookout, :count).by(1)

        lookout = Lookout.last
        expect(lookout.kind).to eq("action")
        expect(lookout.run_scope).to eq("whisper-quiet")
        expect(lookout.run_spell_name).to eq("Whisper Quiet")
        expect(lookout.run_delay).to eq(10)
      end

      it "still makes an ordinary reminder lookout when no spell is named" do
        run(doorbell)

        expect(Lookout.last.kind).to eq("prompt")
        expect(Lookout.last.run_delay).to eq(0)
      end

      it "refuses a spell name that matches nothing rather than wiring up a dud" do
        run(doorbell(run: "Nonexistent Thing"))

        expect(Lookout.count).to eq(0)
      end

      # Nothing builds a payload when a sensor trips, so a filtered attunement would
      # be set up and then never fire — the exact failure a lookout must not have.
      it "refuses a spell whose attunement needs data" do
        Spell.create!(
          user: user, name: "Categorize", attunement: "event:add name::Transaction",
          code: "", enabled: true, familiar_enabled: true
        )

        run(doorbell(run: "Categorize"))

        expect(Lookout.count).to eq(0)
      end

      it "does not both tell someone and run something" do
        run(doorbell(run: "Whisper Quiet", notify: "Chelsea"))

        expect(Lookout.count).to eq(0)
      end

      it "caps an absurd delay rather than holding a job for an hour" do
        run(doorbell(run: "Whisper Quiet", delay: 99_999))

        expect(Lookout.last.run_delay).to eq(Lookout::MAX_ACTION_DELAY)
      end
    end

    describe "firing one" do
      def lookout!(delay:)
        run(doorbell(run: "Whisper Quiet", delay: delay))
        Lookout.last
      end

      it "fires the spell straight away when there's no delay, leaving only a receipt", :aggregate_failures do
        w = lookout!(delay: 0)

        Familiar::LookoutMatcher.fire!(w)

        expect(::Arcana).to have_received(:invoke).with(user, :"whisper-quiet", {}, hash_including(auth: :familiar))
        chip = convo.messages.where("metadata->>'source' = 'lookout'").last
        expect(chip.body).to include("Whisper Quiet")
        expect(chip.metadata["kind"]).to eq("familiar_activity")
        expect(convo.messages.where("metadata->>'kind' = 'familiar_invocation'")).to be_empty
      end

      it "hands a delayed one to a job, which runs it when it lands" do
        w = lookout!(delay: 10)

        Sidekiq::Testing.fake! {
          LookoutActionWorker.clear
          Familiar::LookoutMatcher.fire!(w)

          expect(LookoutActionWorker.jobs.size).to eq(1)
        }
        expect(::Arcana).not_to have_received(:invoke).with(user, :"whisper-quiet", any_args)

        LookoutActionWorker.new.perform(w.id)

        expect(::Arcana).to have_received(:invoke).with(user, :"whisper-quiet", {}, hash_including(auth: :familiar))
      end

      # Ten seconds is short, but "cancel that" inside the window is exactly when
      # someone means it, and a cancelled lookout firing anyway is worse than late.
      it "doesn't run it if the lookout was cancelled inside the window" do
        w = lookout!(delay: 10)
        w.update!(cancelled_at: Time.current)

        LookoutActionWorker.new.perform(w.id)

        expect(::Arcana).not_to have_received(:invoke).with(user, :"whisper-quiet", any_args)
      end
    end

    # `run` can name a sigil and carry its arguments.
    describe "running a sigil with its arguments" do
      let!(:navigate) {
        Spell.create!(
          user: user, name: "Tesla Navigate", familiar_enabled: true, enabled: true,
          attunement: 'sigil("Destination" TAB String)::String', code: ""
        )
      }

      def depart_lookout!(**extra)
        run(doorbell(text: "Heading to Petsmart.", run: "Tesla Navigate", run_args: { destination: "Petsmart" }, **extra))
        Lookout.last
      end

      it "stores the call, arguments and all" do
        w = depart_lookout!

        expect(w.kind).to eq("action")
        expect(w.run_spell_name).to eq("Tesla Navigate")
        expect(w.run_calls).to eq(
          [{ talent_name: :cast_sigil, payload: { name: "Tesla Navigate", destination: "Petsmart" } }],
        )
      end

      it "refuses a sigil that matches nothing" do
        run(doorbell(run: "Teleport", run_args: { destination: "Petsmart" }))

        expect(Lookout.count).to eq(0)
      end

      it "runs the call when the lookout fires, with no model turn" do
        w = depart_lookout!
        ran = nil
        allow(Familiar::ProposalBuilder).to receive(:run_markers!) { |args| ran = args }

        Familiar::LookoutMatcher.fire!(w)

        expect(ran[:markers]).to eq(w.run_calls)
        expect(ran[:body]).to eq("Heading to Petsmart.")
        expect(::Arcana).not_to have_received(:invoke)
      end

      it "reaches the sigil with the destination it was set with" do
        w = depart_lookout!
        called = nil
        allow_any_instance_of(Spell).to receive(:execute) { |spell, *args, **kw|
          called = [spell.name, args, kw]
          nil
        }

        Familiar::LookoutMatcher.fire!(w)

        expect(called&.first).to eq("Tesla Navigate")
        expect(called.inspect).to include("Petsmart")
      end

      describe "a sigil that posts a camera frame" do
        let(:jpeg_b64) {
          Base64.strict_encode64(
            ["ffd8ffe000104a46494600010100000100010000ffdb004300ff" \
             "c00011080001000101011100ffc40014000100000000000000000000000000000000" \
             "09ffc40014100100000000000000000000000000000000ffda000c03010002110311" \
             "003f00bfffd9"].pack("H*"),
          )
        }
        let!(:snapshot) {
          code = <<~ARCANA
            params = Universal.sigilParams({
              givenCam = Keyword.NamedArg("camera")::String
            })::Array
            img = String.new("#{jpeg_b64}")::String
            shown = Familiar.photo(img, "")::Boolean
          ARCANA
          Spell.create!(
            user: user, name: "Camera Snapshot", familiar_enabled: true, enabled: true,
            attunement: 'sigil("Camera" TAB String)::String', code: code
          )
        }

        before { allow(WebPushNotifications).to receive(:send_to_familiar) }

        it "posts the lookout's line and the picture into the thread when it fires", :aggregate_failures do
          run(
            doorbell(
              text:     "Someone's at the front door.",
              run:      "Camera Snapshot",
              run_args: { camera: "doorbell" },
            ),
          )
          w = Lookout.last

          Familiar::LookoutMatcher.fire!(w)

          expect(w.run_calls.first[:payload]).to include(name: "Camera Snapshot", camera: "doorbell")
          expect(convo.messages.where("body LIKE ?", "%Someone's at the front door.%")).to exist
          picture = convo.messages.detect { |message| message.files.attachments.any? }
          expect(picture).to be_present
          expect(picture.files.first.content_type).to eq("image/jpeg")
        end
      end

      it "waits out a delay the same way an invocation does" do
        w = depart_lookout!(delay: 10)
        allow(Familiar::ProposalBuilder).to receive(:run_markers!)

        Sidekiq::Testing.fake! {
          LookoutActionWorker.clear
          Familiar::LookoutMatcher.fire!(w)

          expect(LookoutActionWorker.jobs.size).to eq(1)
        }
        expect(Familiar::ProposalBuilder).not_to have_received(:run_markers!)

        LookoutActionWorker.new.perform(w.id)

        expect(Familiar::ProposalBuilder).to have_received(:run_markers!)
      end
    end

    # An attunement on the front of a whole chain: a saved ritual, or steps written
    # for this one lookout, run with no model turn when the condition hits.
    describe "running a sequence" do
      let(:steps_json) {
        [
          { talent_name: "set_timer", payload: { minutes: 2, then_continue: true } },
          { talent_name: "cast_spell", payload: { name: "Whisper Quiet" } },
        ].to_json
      }
      let!(:ritual) {
        user.rituals.create!(name: "Wind Down", steps: [Ritual.step(:cast_spell, { name: "Whisper Quiet" })])
      }

      it "stores steps written for the lookout, checked the way a ritual's are" do
        run(doorbell(text: "Winding down.", steps: steps_json))

        w = Lookout.last
        expect(w.kind).to eq("action")
        expect(w.run_steps.pluck("talent_name")).to eq(["set_timer", "cast_spell"])
        expect(w.run_spell_name).to include("wait 2 min", "cast spell: Whisper Quiet")
      end

      it "refuses a step that can't run, before anything is armed" do
        run(doorbell(steps: [{ talent_name: "cast_spell", payload: { name: "Teleporter" } }].to_json))

        expect(Lookout.count).to eq(0)
      end

      it "refuses steps alongside a single spell" do
        run(doorbell(run: "Whisper Quiet", steps: steps_json))

        expect(Lookout.count).to eq(0)
      end

      it "plays the steps through the ritual runner when it fires" do
        run(doorbell(text: "Winding down.", steps: steps_json))
        w = Lookout.last
        ran = nil
        allow(Familiar::ProposalBuilder).to receive(:run_markers!) { |args| ran = args }

        Familiar::LookoutMatcher.fire!(w)

        expect(ran[:markers].pluck(:talent_name)).to eq([:set_timer, :cast_spell])
        expect(ran[:body]).to eq("Winding down.")
        expect(w.reload.fired_at).to be_present
      end

      it "names a saved ritual and runs whatever it holds when it fires" do
        run(doorbell(ritual: "wind down"))
        w = Lookout.last
        expect(w.run_ritual_id).to eq(ritual.id)
        expect(w.run_spell_name).to eq("Wind Down")

        allow(Familiar::Rituals).to receive(:run!)
        Familiar::LookoutMatcher.fire!(w)

        expect(Familiar::Rituals).to have_received(:run!).with(ritual, conversation: convo)
      end

      it "says so instead of running a ritual that has been switched off" do
        run(doorbell(ritual: "Wind Down"))
        w = Lookout.last
        ritual.update!(enabled: false)
        allow(Familiar::Rituals).to receive(:run!)

        Familiar::LookoutMatcher.fire!(w)

        expect(Familiar::Rituals).not_to have_received(:run!)
        expect(convo.messages.last.body).to include("Wind Down")
      end

      it "refuses a ritual that doesn't exist" do
        run(doorbell(ritual: "Nope"))

        expect(Lookout.count).to eq(0)
      end
    end
  end

  # Home Assistant posts to /arcana/webhook, which takes the scope off the request,
  # so scopes like `hass-sensor` never appear as a literal in app code. A spell
  # already attuned to a scope is the evidence that it fires.
  describe "on the house, through an integration's scope" do
    let(:talent) { Familiar::Talents[:remind_when] }

    let!(:doorbell) {
      spell!(
        "hass-sensor:location:doorbell type:rang rang:true",
        name:        "Doorbell Rung",
        description: "Sends a push notification when the doorbell sensor reports a ring",
      )
    }
    let!(:cameras) {
      spell!(
        "hass-sensor:location",
        name:        "Hass Cameras",
        description: "Records camera detections (pet, person, vehicle, motion) per location",
      )
    }

    def spell!(attunement, name:, description: nil)
      Spell.create!(
        user: user, name: name, attunement: attunement, description: description,
        code: "// noop", enabled: true
      )
    end

    def ctx
      Familiar::TalentContext.new(user, conversation: convo)
    end

    def set!(attunement, phrase: "when someone is seen at the front door")
      args    = { text: "someone's out front", when: "custom", attunement: attunement, when_phrase: phrase }
      confirm = talent[:confirm].call(args, ctx)
      talent[:execute].call(args.merge(confirm[:resolved]), ctx)
    end

    def detection(location:, subject: "person", detected: true)
      { "detected" => detected, "location" => location, "subject" => subject, "device_name" => "#{location} Cam" }
    end

    before { Rails.cache.clear }

    describe "accepting a scope only an integration fires" do
      it "sets a lookout on it that fires for a person at the doorbell and nothing else", :aggregate_failures do
        result = set!("hass-sensor:location:/^Doorbell$/ subject:person detected:true")
        lookout = Lookout.last

        expect(result[:lookout_id]).to eq(lookout.id)
        expect(lookout.invoked_scope).to eq("hass-sensor")
        expect(lookout.matches?(detection(location: "Doorbell"))).to be(true)
        expect(lookout.matches?(detection(location: "Doorbell", subject: "pet"))).to be(false)
        expect(lookout.matches?(detection(location: "Driveway"))).to be(false)
        expect(lookout.matches?(detection(location: "Doorbell", detected: false))).to be(false)
      end

      it "takes the doorbell ring attunement verbatim off their own spell" do
        set!("hass-sensor:location:doorbell type:rang rang:true", phrase: "when the doorbell rings")
        ring = { "location" => "doorbell", "type" => "rang", "rang" => true }

        expect(Lookout.last.matches?(ring)).to be(true)
      end
    end

    # The relaxation is bounded by real attunements, not by giving up on the check -
    # a scope no spell has ever been attuned to is still a lookout that sits there
    # forever, and they'd never find out.
    describe "still refusing what could never fire" do
      it "rejects an invented scope" do
        expect { set!("hass-doorbel:rang:true") }.to raise_error(/"hass-doorbel"/)
      end

      it "rejects one the person has no spell for, even if someone else does" do
        Spell.create!(
          user:       create(:user),
          name:       "Their sensor",
          attunement: "hass-whatever",
          code:       "// noop",
          enabled:    true,
        )

        expect { set!("hass-whatever:x:1") }.to raise_error(/fire/)
      end

      it "refuses to store one past the talent either" do
        lookout = Lookout.new(
          user: user, conversation: convo, body: "x",
          invoked_scope: "hass-nope", attunement: "hass-nope:x", match: {}
        )

        expect(lookout).not_to be_valid
      end

      # An archived or disabled spell is not evidence the scope still fires.
      it "doesn't count a spell that isn't running" do
        spell!("hass-retired", name: "Old").update!(enabled: false)

        expect { set!("hass-retired:x:1") }.to raise_error(/fire/)
      end
    end

    describe "the invocation actually reaching the lookout" do
      it "fires the lookout off a webhook-shaped invocation, and only for the detection asked for" do
        set!("hass-sensor:location:/^Doorbell$/ subject:person detected:true")
        lookout = Lookout.last
        allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

        ::Arcana.invoke(user, :"hass-sensor", detection(location: "Backyard"))
        expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)

        ::Arcana.invoke(user, :"hass-sensor", detection(location: "Doorbell"))
        expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt).once
        expect(lookout.reload.fired_at).to be_present
      end
    end

    describe "finding it in the first place" do
      let(:guide) { Familiar::Oracle::AttunementTalent.new(user, convo) }

      def search(about)
        JSON.parse(guide.call("about" => about, "scope" => nil))
      end

      # The word they used is "doorbell". Nothing anywhere exposes the string
      # "hass-sensor" to them or to the model, so the search has to bridge it.
      it "bridges the word they said to the scope a spell is attuned to", :aggregate_failures do
        doorbell = search("doorbell")
        expect(doorbell.fetch("matches").pluck("attunement")).to include("hass-sensor:location:doorbell type:rang rang:true")
        # Scope names are unguessable from outside, so the index is how the model
        # learns `hass-sensor` is a thing at all.
        expect(doorbell.fetch("scopes")).to include("hass-sensor" => 2)

        expect(search("front yard camera").fetch("matches").pluck("attunement")).to include("hass-sensor:location")
      end

      it "comes back empty for something not wired, or filler words alone", :aggregate_failures do
        expect(search("aquarium").fetch("matches")).to be_empty
        expect(search("the a my").fetch("matches")).to be_empty
      end
    end
  end

  # "Tell me when Whisper wakes up," asked by someone who isn't the one who logs
  # Whisper's events.
  #
  # Every one of her events is an ActionEvent on the OWNER's account, and
  # LookoutMatcher only looks at lookouts belonging to the user whose invocation fired,
  # so the lookout is owned by him and tells the asker through notify_user.
  describe "on somebody else's events" do
    let(:rocco) { create(:user) }
    let(:eve)   { create(:user, username: "Eve") }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
    let!(:rocco_convo) { Conversation.create!(user: rocco, mode: :familiar, name: "Byte") }
    let!(:eve_convo) { Conversation.create!(user: eve, mode: :familiar, name: "Suki") }
    let(:talent) { Familiar::Talents[:remind_when] }

    before do
      # ChoreHousehold auto-adds its owner (rocco) as a manager member.
      ChoreHouseholdMembership.create!(chore_household: household, user: eve, role: :member)
      rocco.update!(chore_household_id: household.id)
      eve.update!(chore_household_id: household.id)

      # Whisper is the owner's dog wherever this runs, the same way her state
      # crystal and her spells are his.
      allow(User).to receive(:me).and_return(rocco)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
    end

    def set_lookout(user, conversation, target, **extra)
      ctx     = Familiar::TalentContext.new(user, conversation: conversation)
      payload = { text: "🐶 Whisper's up!", when: :whisper, target: target }.merge(extra)
      confirm = talent[:confirm].call(payload, ctx)
      result  = talent[:execute].call(payload.merge(confirm[:resolved]), ctx)
      [Lookout.last, confirm, result]
    end

    describe "who the lookout belongs to" do
      it "owns it by the person whose events they are, and tells the one who asked" do
        lookout, = set_lookout(eve, eve_convo, "up")

        expect(lookout.user).to eq(rocco)          # so the invocation actually reaches it
        expect(lookout.notify_user).to eq(eve)     # and she's still the one told
        expect(lookout.invoked_scope).to eq("event")
        expect(lookout.attunement).to eq("event:action::added name::Whisper notes::Up")
      end

      it "is an ordinary self-lookout when the owner sets it himself" do
        lookout, = set_lookout(rocco, rocco_convo, "up")

        expect(lookout.user).to eq(rocco)
        expect(lookout.notify_user).to be_nil
      end

      it "refuses someone outside the house" do
        stranger = create(:user)
        ctx = Familiar::TalentContext.new(stranger, conversation: Conversation.create!(user: stranger, mode: :familiar, name: "B"))

        payload = { text: "x", when: :whisper, target: "up" }
        expect { talent[:confirm].call(payload, ctx) }.to raise_error(/isn't in your house/)
      end
    end

    describe "which state" do
      it "maps each state, and the words people use for it, to its event note", :aggregate_failures do
        {
          "up"            => "Up",
          "nap"           => "Nap",
          "bedtime"       => "Sleep",
          "home"          => "Home",
          "out"           => "Gone",
          "wakes up"      => "Up",
          "naptime"       => "Nap",
          "comes home"    => "Home",
          "for the night" => "Sleep",
          "overnight"     => "Sleep",
        }.each { |target, notes|
          expect(set_lookout(eve, eve_convo, target).first.attunement).to end_with("notes::#{notes}"), target
        }
      end

      # "Down" or "bed" is a nap as often as bedtime, and guessing silently sets
      # a lookout that fires at the wrong end of the day. "nap" and "bedtime",
      # the answers it asks for, resolve above.
      it "asks which one rather than guessing at a word that could be either", :aggregate_failures do
        ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)

        ["down", "goes down", "sleep", "asleep", "goes to sleep", "bed", "goes to bed"].each { |word|
          payload = { text: "x", when: :whisper, target: word }
          expect { talent[:confirm].call(payload, ctx) }.to raise_error(/bedtime/), word
        }
      end

      it "lists the real states when handed something else" do
        ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)

        payload = { text: "x", when: :whisper, target: "hungry" }
        expect { talent[:confirm].call(payload, ctx) }.to raise_error(/up, nap, bedtime, home, out/)
      end
    end

    # Every one of her events is named "Whisper" and only the notes say which.
    describe "what it matches" do
      it "fires on her waking up and nothing else she does" do
        lookout, = set_lookout(eve, eve_convo, "up")

        expect(lookout.matches?(action: "added", name: "Whisper", notes: "Up")).to be(true)
        expect(lookout.matches?(action: "added", name: "Whisper", notes: "Nap")).to be(false)
        expect(lookout.matches?(action: "added", name: "Whisper", notes: "1")).to be(false)
        expect(lookout.matches?(action: "added", name: "Whisper", notes: "Fed")).to be(false)
        expect(lookout.matches?(action: "removed", name: "Whisper", notes: "Up")).to be(false)
      end
    end

    describe "end to end, off a real event" do
      it "reaches her when he logs Whisper getting up" do
        set_lookout(eve, eve_convo, "up")

        event = rocco.action_events.create!(name: "Whisper", notes: "Up", timestamp: Time.current)
        Arcana.invoke(rocco, :event, event.with_arcana_attrs(action: :added))

        relay = FamiliarRelay.last
        expect(relay).to be_present
        expect(relay.from_user).to eq(rocco)
        expect(relay.to_user).to eq(eve)
        expect(relay.body).to include("Whisper's up!")
      end

      it "stays quiet when she does something else" do
        set_lookout(eve, eve_convo, "up")

        event = rocco.action_events.create!(name: "Whisper", notes: "Fed", timestamp: Time.current)
        expect {
          Arcana.invoke(rocco, :event, event.with_arcana_attrs(action: :added))
        }.not_to change(FamiliarRelay, :count)
      end
    end

    # The alarm talent shares LookoutCondition::CONDITIONS, so "wake me when the puppy
    # gets up" comes along for free.
    describe "the alarm talent" do
      it "hangs an alarm off the same condition" do
        ctx = Familiar::TalentContext.new(eve, conversation: eve_convo)
        confirm = Familiar::Talents[:alarm][:confirm].call(
          { label: "Puppy's up", when: :whisper, target: "up" }, ctx
        )

        expect(confirm[:resolved][:invoked_scope]).to eq("event")
        expect(confirm[:resolved][:attunement]).to eq("event:action::added name::Whisper notes::Up")
      end
    end
  end

  # Cross-user lookouts: "whenever something's added to our Agenda, let him
  # know". The lookout is owned by whoever the invocation is for (an agenda's
  # owner), and delivery is redirected to notify_user's companion.
  describe "owned by one person, telling another" do
    let(:rocco)   { create(:user) }
    let(:chelsea) { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
    let!(:rocco_convo) { Conversation.create!(user: rocco, mode: :familiar, name: "Familiar") }

    before do
      # ChoreHousehold auto-adds its owner (rocco) as a manager member.
      ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :member)
      rocco.update!(chore_household_id: household.id)
      chelsea.update!(chore_household_id: household.id)

      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
    end

    # A lookout aimed at somebody else is a message from whoever set it, waiting on
    # a condition instead of a clock — so it goes out bridged, exactly like an
    # immediate message_partner, rather than poking the recipient's companion with
    # a seed. That's what leaves the sender a copy saying it went.
    describe "LookoutMatcher.fire! with a notify_user" do
      def fire!
        convo = Conversation.create!(user: chelsea, mode: :familiar, name: "Hers")
        lookout = Lookout.create!(
          user: chelsea, notify_user: rocco, conversation: convo,
          kind: "prompt", body: "something landed on the shared agenda",
          invoked_scope: "agenda_item", attunement: "agenda_item:action::created", one_shot: false
        )
        Familiar::LookoutMatcher.fire!(lookout, { name: "Vet appt" })
        lookout
      end

      it "relays it from whoever set it, with the detail, and leaves the sender a copy", :aggregate_failures do
        lookout = fire!

        relay = FamiliarRelay.last
        expect(relay.from_user).to eq(chelsea)
        expect(relay.to_user).to eq(rocco)
        expect(relay.body).to include("something landed on the shared agenda", "Vet appt")
        expect(lookout.reload.last_fired_at).to be_present

        copy = chelsea.messages.where("metadata->>'source' = 'relay_copy'").last
        expect(copy&.body).to include("something landed on the shared agenda")
      end

      # An `event` lookout matches on the event NAME, so the payload's name only
      # restates the attunement and is not news to the recipient.
      it "doesn't staple on a detail that only restates what the lookout matched" do
        lookout = Lookout.create!(
          user: rocco, notify_user: chelsea, conversation: rocco_convo,
          kind: "prompt", body: "I'm on my way home.",
          invoked_scope: "event", attunement: "event:name::Transaction action::added",
          one_shot: true
        )
        Familiar::LookoutMatcher.fire!(lookout, { "name" => "Transaction", "action" => "added" })

        expect(FamiliarRelay.last.body).to eq("I'm on my way home.")
      end
    end

    describe "remind_when on an agenda" do
      it "owns the lookout by the calendar's owner and routes the heads-up to the requester" do
        # Chelsea owns the shared calendar; Rocco (editor) sets up the lookout.
        agenda = Agenda.create!(user: chelsea, name: "Ours")
        AgendaShare.create!(agenda: agenda, user: rocco, permission: :editor)

        talent = Familiar::Talents[:remind_when]
        ctx = Familiar::TalentContext.new(rocco, conversation: rocco_convo)
        payload = { text: "something was added to Ours", when: :agenda, target: "Ours", repeat: true }
        confirm = talent[:confirm].call(payload, ctx)
        talent[:execute].call(payload.merge(confirm[:resolved]), ctx)

        lookout = Lookout.last
        expect(lookout.invoked_scope).to eq("agenda_item")
        expect(lookout.user).to eq(chelsea)            # owner, so the invocation reaches it
        expect(lookout.notify_user).to eq(rocco)       # requester still gets told
        expect(lookout.attunement).to eq("agenda_item:action::created agenda_id::#{agenda.id}")
      end

      it "sends a household member a heads-up on their own condition (notify arg)" do
        talent = Familiar::Talents[:remind_when]
        ctx = Familiar::TalentContext.new(rocco, conversation: rocco_convo)
        payload = { text: "Rocco finished the dishes", when: :chore, target: "dishes", notify: chelsea.username, repeat: true }
        confirm = talent[:confirm].call(payload, ctx)
        result  = talent[:execute].call(payload.merge(confirm[:resolved]), ctx)

        lookout = Lookout.last
        expect(lookout.user).to eq(rocco)              # fires on Rocco's own chore
        expect(lookout.notify_user).to eq(chelsea)
        expect(result[:recipient_name]).to eq(chelsea.first_name)
      end
    end

    describe "agenda_item is a watchable scope" do
      it "matches on agenda_id + created action" do
        lookout = Lookout.new(invoked_scope: "agenda_item", attunement: "agenda_item:action::created agenda_id::42")
        expect(lookout.matches?({ action: "created", agenda_id: 42, name: "x" })).to be(true)
        expect(lookout.matches?({ action: "created", agenda_id: 99 })).to be(false)
        expect(lookout.matches?({ action: "updated", agenda_id: 42 })).to be(false)
      end
    end
  end
end
