require "rails_helper"

# A lookout that DOES something instead of saying something.
#
# The load-bearing property is that no model sits between the sensor and the
# light: the spell is resolved when the lookout is SET, so firing it is an
# invocation and a receipt, at 2am, with nothing to think about.
RSpec.describe "Lookout actions" do
  let(:user)   { create(:user) }
  # `hass-sensor` isn't in KNOWN_SCOPES; it's recognized because a real spell
  # is attuned to it. Mirrors how the house sensors actually work.
  let!(:sensor_spell) {
    Spell.create!(
      user: user, name: "Doggy Door Log", attunement: "hass-sensor:device_name::doggy_door",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

  let!(:quiet) {
    Spell.create!(
      user: user, name: "Whisper Quiet", attunement: "whisper-quiet", description: "Drops the volume",
      code: "", enabled: true, familiar_enabled: true
    )
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(::Arcana).to receive(:invoke).and_return(true)
    Rails.cache.delete("arcana:wired_scopes:#{user.id}")
  end

  def run(payload)
    markers = [{ talent_name: :remind_when, payload: payload, span: [0, 0] }]
    Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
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
