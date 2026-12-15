require "rails_helper"

# A ritual is a name for a sequence: "prep my printer" is power the printer on,
# wait a minute, then preheat. It stores the same markers a live turn produces
# and replays them through ProposalBuilder, so ordering, gates and waits all
# come along for free.
RSpec.describe "Rituals" do
  let(:user)    { create(:user) }
  let(:partner) { create(:user) }
  let(:her)     { partner.username }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(Familiar::CompanionRelay).to receive(:deliver!)
    allow(::Arcana).to receive(:invoke).and_return(true)
    ChoreHouseholdMembership.create!(chore_household: household, user: partner, role: :member)
    user.update!(chore_household_id: household.id)
    partner.update!(chore_household_id: household.id)
    convo.update_columns(familiar_theme: "byte")
  }

  def turn!(body, tool_calls, text: "Here you go.")
    inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body)
    client  = FakeFamiliarClient.new([{ tool_calls: tool_calls }, { text: text }])
    Familiar::Oracle::Turn.run!(inbound, client: client)
    client
  end

  # One round, prose only, no calls — the shape a reply takes when the model
  # writes about doing something instead of doing it.
  def says!(body, text)
    inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body)
    Familiar::Oracle::Turn.run!(inbound, client: FakeFamiliarClient.new([{ text: text }, { text: text }]))
  end

  def run_call(name)
    { name: :run_ritual, call_id: "r1", arguments: { "name" => name } }
  end

  def chips
    convo.messages.where(direction: :inbound).order(:id).select { |m|
      m.metadata.is_a?(Hash) && m.metadata["kind"] == "familiar_activity"
    }
  end

  # Two message_partner calls leave the same receipt text, so the chip BODY
  # can't tell them apart. The arguments it ran with can.
  def told
    chips.filter_map { |c| c.metadata.dig("args", "message") }
  end

  def timers
    Timer.where(user_id: user.id, kind: :countdown).order(:id)
  end

  def timer_gates
    ConversationAction.where(conversation: convo, talent_name: Familiar::ProposalBuilder::TIMER_GATE).order(:id)
  end

  def checklists
    ConversationAction.where(conversation: convo, talent_name: "familiar_proposals").order(:id)
  end

  def ritual!(name, steps, **attrs)
    Ritual.create!(user: user, name: name, steps: steps, **attrs)
  end

  def tell_step(message)
    Ritual.step(:message_partner, { to: her, message: message })
  end

  # ---- running one ---------------------------------------------------------

  describe "running a ritual" do
    it "runs every step, in the order it was saved, and counts the run" do
      ritual = ritual!("Nightly", [tell_step("locking up"), tell_step("night")])

      turn!("do the nightly thing", [run_call("Nightly")])

      expect(told).to eq(["locking up", "night"])
      expect(ritual.reload.run_count).to eq(1)
      expect(ritual.last_run_at).to be_present
    end

    it "matches the name loosely, the way they'd actually say it" do
      ritual!("Prep Printer", [tell_step("printer's on")])

      turn!("prep the printer please", [run_call("prep printer")])

      expect(chips.length).to eq(1)
    end

    # A transposition walks past every substring branch of the name match.
    it "runs the saved one when the words come back in a different order" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      ritual!("water cup", [Ritual.step(:complete_chore, { chore: "8oz Water", count: 3 })])

      turn!("log cup water", [run_call("cup water")])

      expect(ChoreCompletion.where(user_id: user.id).count).to eq(3)
    end

    it "says so rather than running something else when nothing matches" do
      ritual!("Nightly", [tell_step("night")])

      client = turn!("do the morning thing", [run_call("Morning Sweep")])

      expect(chips).to be_empty
      # Across every call, not the last one: a turn that runs nothing gets a
      # second attempt built fresh from the thread. See Turn#start_over?.
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["status"]).to eq("failed")
      expect(output["error"]).to match(/no ritual called/i)
    end

    it "doesn't reach for a ritual that merely shares a word with the request" do
      ritual!("water cup", [tell_step("night")])

      client = turn!("prep the printer", [run_call("prep printer")])

      expect(chips).to be_empty
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/no ritual called/i)
    end

    it "leaves a disabled ritual alone" do
      ritual!("Nightly", [tell_step("night")], enabled: false)

      turn!("nightly", [run_call("Nightly")])

      expect(chips).to be_empty
    end
  end

  # ---- the message that IS the name ----------------------------------------

  # A message that is exactly a saved name runs it, whether or not the model
  # called run_ritual.
  describe "a message that is nothing but a ritual's name" do
    it "runs it even when the turn only talks, counts it, and keeps the reply", :aggregate_failures do
      ritual = ritual!("good night", [tell_step("dark"), tell_step("monitors off")])

      says!("Good night", "Good night! Sleep well. 💙")

      expect(told).to eq(["dark", "monitors off"])
      expect(ritual.reload.run_count).to eq(1)
      expect(ritual.last_run_at).to be_present
      expect(convo.messages.where(direction: :inbound).order(:id).first.body).to include("Sleep well")
    end

    # The saved sequence replaces a partial improvisation outright.
    it "replaces steps the turn improvised instead" do
      ritual!("good night", [tell_step("dark"), tell_step("monitors off")])

      turn!("Good night", [{ name: :message_partner, call_id: "m1", arguments: { "to" => her, "message" => "by hand" } }])

      expect(told).to eq(["dark", "monitors off"])
    end

    it "does not count it twice when the model called it properly" do
      ritual = ritual!("good night", [tell_step("dark")])

      turn!("Good night", [run_call("good night")])

      expect(ritual.reload.run_count).to eq(1)
    end

    # Every word that isn't the name is content the name doesn't account for.
    it "stays out of a sentence or a question that merely contains the name" do
      ritual!("good night", [tell_step("dark")])

      says!("have a good night, and remind me about the bins", "You got it.")
      says!("what does my good night ritual do", "It kills the lights.")

      expect(told).to be_empty
    end

    it "reads through filler and a one-letter typo" do
      ritual!("good night", [tell_step("dark")])

      says!("run my good night please", "On it.")
      says!("Good noght", "Night night.")

      expect(told).to eq(["dark", "dark"])
    end

    it "takes no typo in a short word" do
      ritual!("lamp on", [tell_step("lamp")])

      says!("lamp in", "Okay.")

      expect(told).to be_empty
    end

    it "leaves a disabled one switched off" do
      ritual!("good night", [tell_step("dark")], enabled: false)

      says!("Good night", "Night!")

      expect(told).to be_empty
    end

    # A shortening counts when its words are all IN one name, only one ritual
    # answers to them, and there is more than one word.
    it "runs it when they shortened their own name for it" do
      ritual!("Puppy Window mode", [tell_step("blind open")])

      says!("puppy mode", "Puppy Window mode’s on.")

      expect(told).to eq(["blind open"])
    end

    it "stays out when one word is all there is to go on" do
      ritual!("Puppy Window mode", [tell_step("blind open")])

      says!("puppy", "What about the puppy?")

      expect(told).to be_empty
    end

    it "stays out when two rituals answer to the same shortening" do
      ritual!("Puppy Window mode", [tell_step("blind open")])
      ritual!("Puppy Window shut", [tell_step("blind shut")])

      says!("puppy window", "Which one?")

      expect(told).to be_empty
    end

    it "still takes the exact name over a ritual it is also short for" do
      ritual!("good night", [tell_step("dark")])
      ritual!("good night early wind down", [tell_step("early")])

      says!("good night", "Night!")

      expect(told).to eq(["dark"])
    end
  end

  # ---- a step that stopped pointing anywhere -------------------------------

  # Steps hold NAMES and re-resolve every run, so a renamed chore leaves a
  # step that points nowhere. The run must fail whole and say why.
  describe "a ritual that can't run any more" do
    let!(:rotten) {
      ritual!("Water Cup", [Ritual.step(:complete_chore, { chore: "Drink Water", count: 3 })])
    }

    it "tells the model why and records nothing", :aggregate_failures do
      client = turn!("water cup", [run_call("Water Cup")])

      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["status"]).to eq("failed")
      expect(output["error"]).to match(/no chore matching/i)
      expect(ChoreCompletion.where(user_id: user.id)).to be_empty
      expect(rotten.reload.run_count).to eq(0)
    end

    # Saying the name outright reaches the steps without run_ritual, so it
    # must not walk around this check.
    it "is not forced into running by the person saying its name" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      rotten.update!(steps: [
        Ritual.step(:message_partner, { to: her, message: "drinking" }),
        Ritual.step(:complete_chore, { chore: "Drink Water" }),
      ])

      says!("water cup", "Done!")

      expect(told).to be_empty
      expect(rotten.reload.run_count).to eq(0)
    end

    # All or nothing: the half that ran would look like the whole thing worked.
    it "holds back the steps that WOULD have worked" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      rotten.update!(steps: [
        Ritual.step(:message_partner, { to: her, message: "drinking" }),
        Ritual.step(:complete_chore, { chore: "Drink Water" }),
      ])

      turn!("water cup", [run_call("Water Cup")])

      expect(told).to be_empty
    end
  end

  # ---- the whole point: a wait inside a saved sequence ----------------------

  describe "a ritual with a wait in it" do
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    let!(:ritual) {
      ritual!("Prep Printer", [
        tell_step("printer's on"),
        Ritual.step(:set_timer, { seconds: 60, then_continue: true }),
        tell_step("preheating now"),
      ])
    }

    it "holds the steps after the wait, says so, and picks them up when the timer fires", :aggregate_failures do
      client = turn!("prep my printer", [run_call("Prep Printer")])
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])

      expect(told).to eq(["printer's on"])
      expect(timer_gates.count).to eq(1)
      expect(output["status"]).to eq("waiting")

      Familiar::Timers.on_fired(timers.last)

      expect(told).to eq(["printer's on", "preheating now"])
      expect(timer_gates.first.reload.state).to eq("decided")
    end
  end

  # ---- handed a value each time ----------------------------------------------

  # "Sleep timer 30": the ritual **sleep timer**, given 30 minutes. Said that
  # way it runs without the model having to choose anything, and the TV call
  # waits behind the countdown whatever else the turn does.
  describe "a ritual that's handed a value" do
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    let!(:tv) {
      Spell.create!(
        user: user, name: "HASS TV", familiar_enabled: true, enabled: true, code: "",
        attunement: 'sigil("State" TAB String)::String'
      )
    }
    let(:steps) {
      [
        Ritual.step(:set_timer, { minutes: "{{minutes}}", then_continue: true }),
        Ritual.step(:cast_spell, { name: "HASS TV", state: "off" }),
      ]
    }
    let(:sleep_timer) { ritual!("Sleep timer", steps, metadata: { "inputs" => ["minutes"] }) }

    before { allow(Arcana::Casting).to receive(:call) }

    it "saves the input with it, and keeps the placeholder in the step" do
      turn!("when I say sleep timer and a number, turn the TV off in that many minutes", [{
        name:      :save_ritual,
        call_id:   "s1",
        arguments: { "name" => "Sleep timer", "inputs" => "minutes", "steps" => JSON.generate(steps) },
      }])

      ritual = user.rituals.find_by!(name: "Sleep timer")
      expect(ritual.inputs).to eq(["minutes"])
      expect(ritual.steps.first["payload"]["minutes"]).to eq("{{minutes}}")
    end

    # The model reads the argument off the attunement, capital and all.
    it "takes an argument spelled the way the spell's signature spells it" do
      tv.update!(attunement: 'sigil("Action" TAB ["on" "off"]("on"))::String')
      ctx = Familiar::TalentContext.new(user)

      expect {
        Familiar::Rituals.sanitize([{ "talent_name" => "cast_spell", "payload" => { "name" => "HASS TV", "Action" => "off" } }], ctx)
      }.not_to raise_error
    end

    it "refuses a placeholder that isn't one of its inputs" do
      expect {
        ritual!("Sleep timer", steps, metadata: { "inputs" => ["mins"] })
      }.to raise_error(ActiveRecord::RecordInvalid, /\{\{minutes\}\}/)
    end

    it "runs when it's said with the value, and the TV goes off only when the time is up", :aggregate_failures do
      sleep_timer

      ["Sleep timer 30", "sleep timer thirty"].each { |said|
        Timer.where(user_id: user.id).delete_all
        says!(said, "Thirty minutes, then the TV's off.")

        timer = timers.last
        expect(timer.duration_ms).to eq(30.minutes.in_milliseconds), said
        expect(Arcana::Casting).not_to have_received(:call)
      }

      Familiar::Timers.on_fired(timers.last)

      expect(Arcana::Casting).to have_received(:call).once
    end

    # The model reaching for the TV itself is the ritual being done by hand,
    # and the by-hand TV call is the one that goes off on the spot.
    it "holds a by-hand TV call and runs the ritual instead" do
      sleep_timer

      turn!("Sleep timer 30", [{ name: :cast_sigil, call_id: "c1", arguments: { "name" => "HASS TV", "args" => { "state" => "off" } } }])

      expect(Arcana::Casting).not_to have_received(:call)
      expect(timers.last.duration_ms).to eq(30.minutes.in_milliseconds)
    end

    it "is the model's to ask about when it's said without the value" do
      sleep_timer

      says!("sleep timer", "How many minutes?")

      expect(timers).to be_empty
    end

    it "tells the model what's missing when it's run without one" do
      sleep_timer

      client = turn!("sleep timer please", [run_call("Sleep timer")])
      outputs = client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }

      expect(JSON.parse(outputs.first[:output]).to_s).to include("needs minutes")
      expect(Arcana::Casting).not_to have_received(:call)
    end

    it "tells the model a shortcut being set up is a ritual to save, and leaves other sentences alone" do
      [
        "If I ever say sleep timer followed by a number, it means I want you to turn off the tv in that many minutes.",
        "When I say good night, turn off the lights and lock up",
        "whenever I say movie time I want you to dim the lights",
      ].each { |said| expect(Familiar::Oracle::Turn.teaching_directive(said)).to be_present, said }

      [
        "When I say goodbye to her, I cry",
        "if I say it out loud it sounds weird",
        "turn the tv off in 30",
      ].each { |said| expect(Familiar::Oracle::Turn.teaching_directive(said)).to be_nil, said }
    end

    it "lists what it takes in the prompt" do
      sleep_timer

      expect(Familiar::Personality.send(:rituals_block, user)).to include("**Sleep timer** (takes minutes)")
    end
  end

  # ---- saving ---------------------------------------------------------------

  describe "saving one they described" do
    def save_call(name, steps)
      {
        name:      :save_ritual,
        call_id:   "s1",
        arguments: { "name" => name, "steps" => JSON.generate(steps) },
      }
    end

    it "stores the steps as given, ready to replay" do
      turn!("when I say nightly, tell her goodnight", [
        save_call("Nightly", [{ talent_name: "message_partner", payload: { to: her, message: "goodnight" } }]),
      ])

      ritual = user.rituals.find_by(name: "Nightly")
      expect(ritual.steps.length).to eq(1)
      expect(ritual.steps.first["talent_name"]).to eq("message_partner")
      expect(ritual.steps.first["payload"]).to include("message" => "goodnight")
    end

    it "replaces the steps when they save over a name, rather than making a second one" do
      ritual!("Nightly", [tell_step("old")])

      turn!("change nightly", [
        save_call("Nightly", [{ talent_name: "message_partner", payload: { to: her, message: "new" } }]),
      ])

      expect(user.rituals.count).to eq(1)
      expect(user.rituals.first.steps.first["payload"]["message"]).to eq("new")
    end

    # Re-saving fixes the saved steps without running any of them live.
    it "fixes a ritual by re-saving it, leaving nothing behind from the old one" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      ritual!("Water Cup", [
        Ritual.step(:complete_chore, { chore: "8oz Water", count: 3 }),
        Ritual.step(:log_event, { name: "Water", count: 3 }),
      ])

      turn!("there shouldn't be an event in that one", [
        save_call("Water Cup", [{ talent_name: "complete_chore", payload: { chore: "8oz Water", count: 3 } }]),
      ])

      steps = user.rituals.find_by(name: "Water Cup").steps
      expect(steps.map { |s| s["talent_name"] }).to eq(["complete_chore"])
      expect(ActionEvent.where(user_id: user.id)).to be_empty
    end

    it "takes a step written flat, not just one wrapped in a payload" do
      turn!("save the preheat spell as prep my printer", [
        save_call("Prep", [{ talent_name: "message_partner", to: her, message: "flat" }]),
      ])

      ritual = user.rituals.find_by(name: "Prep")
      expect(ritual.steps.first["payload"]).to include("to" => her, "message" => "flat")
    end

    it "doesn't mistake the talent's own name for one of its arguments" do
      client = turn!("save this", [save_call("Nope", [{ name: "message_partner" }])])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/missing required arg/i)
    end

    # Shape is not the question; whether it points at anything is.
    it "refuses a step aimed at something that doesn't exist" do
      client = turn!("save that as water cup", [
        save_call("Water Cup", [{ talent_name: "complete_chore", payload: { chore: "Drink Water", count: 3 } }]),
      ])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/no chore matching/i)
    end

    it "saves the same step once the chore is real" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")

      turn!("save that as water cup", [
        save_call("Water Cup", [{ talent_name: "complete_chore", payload: { chore: "8oz Water", count: 3 } }]),
      ])

      steps = user.rituals.find_by(name: "Water Cup").steps
      expect(steps.first["payload"]).to include("chore" => "8oz Water", "count" => 3)
    end

    # Resolution is a check, not a rewrite: the step keeps the NAME so every run
    # re-resolves it, rather than freezing today's id.
    it "keeps the name rather than the id confirm resolved it to" do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")

      turn!("save that", [
        save_call("Water Cup", [{ talent_name: "complete_chore", payload: { chore: "8oz water" } }]),
      ])

      payload = user.rituals.find_by(name: "Water Cup").steps.first["payload"]
      expect(payload).to include("chore" => "8oz water")
      expect(payload.keys).not_to include("chore_id")
    end

    it "refuses a step whose talent doesn't exist instead of saving something broken" do
      client = turn!("save this", [
        save_call("Nope", [{ talent_name: "launch_rocket", payload: {} }]),
      ])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/no talent called/i)
    end

    it "refuses a step that's missing a required argument" do
      client = turn!("save this", [
        save_call("Nope", [{ talent_name: "message_partner", payload: { to: her } }]),
      ])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/missing required arg/i)
    end

    it "keeps a call that only means something once out of a ritual" do
      client = turn!("save this", [
        save_call("Nope", [{ talent_name: "dispel", payload: {} }]),
      ])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/can't be saved in a ritual/i)
    end
  end

  # ---- saving what just happened -------------------------------------------

  describe "saving what it just did" do
    def capture_call(name, count)
      { name: :save_ritual, call_id: "s1", arguments: { "name" => name, "capture_last" => count } }
    end

    it "reads the steps back off the calls that actually ran" do
      turn!("tell her twice", [
        { name: :message_partner, call_id: "a", arguments: { "to" => her, "message" => "one" } },
        { name: :message_partner, call_id: "b", arguments: { "to" => her, "message" => "two" } },
      ])

      turn!("save that as nightly", [capture_call("Nightly", 2)])

      ritual = user.rituals.find_by(name: "Nightly")
      expect(ritual.steps.map { |s| s["payload"]["message"] }).to eq(%w[one two])
    end

    it "saves only the last N, so an unrelated earlier call doesn't ride along" do
      turn!("tell her", [{ name: :message_partner, call_id: "a", arguments: { "to" => her, "message" => "old" } }])
      turn!("tell her again", [{ name: :message_partner, call_id: "b", arguments: { "to" => her, "message" => "new" } }])

      turn!("save that", [capture_call("Nightly", 1)])

      expect(user.rituals.first.steps.map { |s| s["payload"]["message"] }).to eq(["new"])
    end

    # Repeated calls collapse into ONE row whose `args` still say one; the
    # count lives on the row and has to be what the capture saves.
    it "keeps the count when the calls it saves were collapsed into one row, and replays it", :aggregate_failures do
      create(:chore, created_by_user: user, chore_household: household, name: "8oz Water")
      turn!("drank three waters", [
        { name: :complete_chore, call_id: "a", arguments: { "chore" => "8oz Water" } },
        { name: :complete_chore, call_id: "b", arguments: { "chore" => "8oz Water" } },
        { name: :complete_chore, call_id: "c", arguments: { "chore" => "8oz Water" } },
      ])

      turn!("save that as water cup", [capture_call("Water Cup", 1)])

      payload = user.rituals.find_by(name: "Water Cup").steps.first["payload"]
      expect(payload).to include("chore" => "8oz Water", "count" => 3)

      turn!("water cup", [run_call("Water Cup")])

      expect(ChoreCompletion.where(user_id: user.id).count).to eq(6)
    end

    it "says it has nothing to save rather than inventing steps" do
      client = turn!("save that", [capture_call("Nightly", 2)])

      expect(user.rituals.count).to eq(0)
      output = JSON.parse(client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["error"]).to match(/can't find anything/i)
    end

    # The model cannot see its own activity chips (History keeps them out), so a
    # capture is the only honest way to save what just ran.
    it "captures a wait with its then_continue intact, so the saved copy still pauses" do
      Sidekiq::Testing.fake! {
        turn!("tell her, wait a minute, tell her again", [
          { name: :message_partner, call_id: "a", arguments: { "to" => her, "message" => "one" } },
          { name: :set_timer, call_id: "b", arguments: { "seconds" => 60, "then_continue" => true } },
          { name: :message_partner, call_id: "c", arguments: { "to" => her, "message" => "two" } },
        ])
        Familiar::Timers.on_fired(Timer.where(user_id: user.id, kind: :countdown).order(:id).last)

        turn!("save that as prep", [capture_call("Prep", 3)])
      }

      steps = user.rituals.find_by(name: "Prep").steps
      expect(steps.pluck("talent_name")).to eq(%w[message_partner set_timer message_partner])
      expect(steps[1]["payload"]).to include("then_continue" => true)
    end
  end

  # ---- storing arguments rather than resolved ids ---------------------------

  describe "what a step stores" do
    it "keeps the name that was asked for, not the id it resolved to" do
      create(:chore, created_by_user: user, chore_household: household, name: "Feed Byte")

      turn!("fed byte", [
        { name: :complete_chore, call_id: "a", arguments: { "chore" => "feed byte" } },
      ])
      turn!("save that", [
        { name: :save_ritual, call_id: "s1", arguments: { "name" => "Feed", "capture_last" => 1 } },
      ])

      payload = user.rituals.find_by(name: "Feed").steps.first["payload"]
      expect(payload).to include("chore" => "feed byte")
      expect(payload.keys).not_to include("chore_id", "chore_name")
    end

    it "resolves the name fresh at run time rather than trusting a saved id" do
      create(:chore, created_by_user: user, chore_household: household, name: "Feed Byte")
      ritual!("Feed", [Ritual.step(:complete_chore, { chore: "feed byte" })])

      turn!("feed ritual", [run_call("Feed")])

      expect(ChoreCompletion.where(user_id: user.id).count).to eq(1)
    end
  end

  # ---- forgetting -----------------------------------------------------------

  describe "deleting one" do
    it "removes it once the row is tapped" do
      ritual!("Nightly", [tell_step("night")])

      turn!("drop the nightly ritual", [
        { name: :forget_ritual, call_id: "f1", arguments: { "name" => "Nightly" } },
      ])
      action = checklists.last
      Familiar::ProposalExecutor.perform(action.id, action.buttons.pluck("id"))

      expect(user.rituals.count).to eq(0)
    end
  end

  # ---- a save that didn't take can't read as one that did -------------------

  # A reply claiming a save, run or count that never happened is retracted.
  describe "when the call didn't land" do
    def reply
      convo.messages.where(direction: :inbound).order(:id).last
    end

    it "retracts a claim that a ritual was saved when nothing was" do
      turn!(
        "save that as prep my printer",
        [{ name: :save_ritual, call_id: "s1", arguments: { "name" => "Prep", "steps" => "not json" } }],
        text: "Saved as **prep my printer**. It now runs the preheat spell.",
      )

      expect(user.rituals.count).to eq(0)
      expect(reply.body).to eq(
        "That didn't go through, so nothing happened. What stopped it: steps needs to be a JSON " \
        "array of {talent_name, payload}.",
      )
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    it "retracts a claim that a ritual is running when it doesn't exist" do
      turn!("prep my printer", [run_call("Prep")], text: "Yesss, running **prep my printer** now.")

      expect(reply.body).to eq("That didn't go through, so nothing happened. What stopped it: no ritual called \"Prep\".")
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    it "leaves an honest offer alone" do
      turn!("prep my printer", [run_call("Prep")], text: "I can save that as a ritual if you want.")

      expect(reply.body).to eq("I can save that as a ritual if you want.")
    end

    it "retracts a count nothing recorded" do
      says!("drank water cup", "Yesss, I counted **drank water cup** as **8oz Water**.")

      expect(reply.body).to eq(Familiar::Oracle::Turn::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    it "leaves an offer to count alone" do
      says!("drank water cup", "Want me to count that as 3?")

      expect(reply.body).to eq("Want me to count that as 3?")
    end
  end

  # ---- what Familiar sees ------------------------------------------------------

  describe "the rituals index" do
    it "lists them with a readable summary of what each one does" do
      steps = [
        Ritual.step(:set_timer, { seconds: 60, then_continue: true }),
        tell_step("preheating"),
      ]
      ritual!("Prep Printer", steps, description: "Gets the printer going")

      row = Familiar::Context.build(user, convo)[:rituals].first

      expect(row[:name]).to eq("Prep Printer")
      expect(row[:description]).to eq("Gets the printer going")
      expect(row[:steps].length).to eq(2)
    end

    it "leaves a disabled ritual out, so Familiar can't offer one that won't run" do
      ritual!("Off", [tell_step("night")], enabled: false)

      expect(Familiar::Context.build(user, convo)[:rituals]).to be_empty
    end
  end

  # The names have to be in the prompt, not behind get_context.
  describe "the names in the prompt" do
    def prompt = Familiar::Personality.for(user, conversation: convo)

    it "lists every saved name, with what it's for" do
      ritual!("water cup", [tell_step("night")], description: "Three waters")

      expect(prompt).to include("water cup", "Three waters")
    end

    it "leaves a switched-off one out, so it can't be offered" do
      ritual!("Lamp Sweep", [tell_step("night")], enabled: false)

      expect(prompt).not_to include("Lamp Sweep")
    end

    it "costs nothing for the people who never saved one" do
      expect(Familiar::Personality.rituals_block(user)).to be_nil
    end
  end

  # `rituals` shows each step as a phrase, never its arguments, so re-saving a
  # sequence from what the model can see drops every argument the phrase omits.
  # edit_ritual changes one value on one step and leaves the rest.
  describe "editing one step" do
    let(:user)  { create(:user) }
    let!(:list) { List.create!(name: "Groceries").tap { |l| UserList.create!(user: user, list: l) } }
    let!(:other_list) { List.create!(name: "Hardware").tap { |l| UserList.create!(user: user, list: l) } }
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
    }
    let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }
    let(:talent) { Familiar::Talents[:edit_ritual] }

    let!(:ritual) {
      user.rituals.create!(
        name:  "shopping run",
        steps: [
          Ritual.step(:add_list_item, { list: "Groceries", item: "milk", category: "weekly" }),
          Ritual.step(:add_list_item, { list: "Groceries", item: "bread" }),
        ],
      )
    }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def edit!(payload)
      talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
    end

    def steps = ritual.reload.steps

    describe "changing one value" do
      it "writes the new value onto the step they named and leaves every other step as it was" do
        edit!(name: "shopping run", step: 2, set: '{"item":"sourdough"}')

        expect(steps[1]["payload"]["item"]).to eq("sourdough")
        expect(steps[0]["payload"]).to eq("list" => "Groceries", "item" => "milk", "category" => "weekly")
      end

      # Replacing the payload wholesale is how a correction quietly drops the
      # argument nobody mentioned.
      it "keeps the arguments of that step that weren't named" do
        edit!(name: "shopping run", step: 1, set: '{"item":"oat milk"}')

        expect(steps[0]["payload"]).to eq("list" => "Groceries", "item" => "oat milk", "category" => "weekly")
      end

      it "can change more than one argument at once" do
        edit!(name: "shopping run", step: 1, set: '{"item":"nails","list":"Hardware"}')

        expect(steps[0]["payload"]).to include("item" => "nails", "list" => "Hardware")
      end

      it "matches the ritual name loosely, like every other ritual talent" do
        expect { edit!(name: "shopping", step: 1, set: '{"item":"oat milk"}') }
          .to change { steps[0]["payload"]["item"] }.to("oat milk")
      end

      it "shows the before and after on the chip" do
        resolved = talent[:confirm].call({ name: "shopping run", step: 2, set: '{"item":"sourdough"}' }, ctx)[:resolved]

        expect(talent[:label].call(resolved, ctx)[:sub]).to include("bread", "sourdough")
      end
    end

    describe "what it refuses" do
      def confirm(payload) = talent[:confirm].call(payload, ctx)

      it "refuses a ritual that isn't theirs, a step it doesn't have, and a set that isn't a JSON object" do
        expect { confirm(name: "wind down", step: 1, set: '{"item":"x"}') }.to raise_error(/no ritual called/)
        expect { confirm(name: "shopping run", step: 5, set: '{"item":"x"}') }.to raise_error(/no step 5/)
        # The model counts from 1.
        expect { confirm(name: "shopping run", step: 0, set: '{"item":"x"}') }.to raise_error(/no step 0/)
        expect { confirm(name: "shopping run", step: 1, set: "item = milk") }.to raise_error(/JSON object/)
        expect { confirm(name: "shopping run", step: 1, set: "{}") }.to raise_error(/at least one argument/)
      end

      # The same gate a fresh save goes through: nobody re-reads a saved
      # sequence, so a step that resolves to nothing fails silently every time.
      it "refuses a value that matches nothing of theirs, and writes nothing" do
        expect { edit!(name: "shopping run", step: 1, set: '{"list":"Kayaks"}') }
          .to raise_error(/no list matching/)
        expect(steps[0]["payload"]["list"]).to eq("Groceries")
      end

      # Rewriting the identical payload and calling it fixed hides that the fault
      # is somewhere else.
      describe "an edit that would change nothing" do
        it "refuses rather than writing the same values again, leaving updated_at alone" do
          was = ritual.updated_at

          expect { edit!(name: "shopping run", step: 1, set: '{"item":"milk"}') }.to raise_error(/already set/)
          expect(ritual.reload.updated_at).to eq(was)
        end

        it "still allows repeating one value while changing another, or copying a different step" do
          edit!(name: "shopping run", step: 1, set: '{"list":"Groceries","item":"oat milk"}')
          expect(steps[0]["payload"]).to eq("list" => "Groceries", "item" => "oat milk", "category" => "weekly")

          edit!(name: "shopping run", step: 2, set: '{"item":"oat milk"}')
          expect(steps[1]["payload"]["item"]).to eq("oat milk")
        end
      end
    end
  end

  # A ritual has no model turn behind it, so a lookup has nobody to report to
  # and is dropped. Talents that answer AND act (`cast_sigil`,
  # `print_again`) must still run, and carry their answer up to the person.
  describe "steps that answer as well as act" do
    let(:user) { create(:user) }
    let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def chips
      convo.messages.where("metadata->>'kind' = 'familiar_activity'").order(:created_at)
    end

    def run(markers)
      Familiar::ProposalBuilder.run_markers!(
        user: user, conversation: convo, markers: markers, body: "Lighting up **Yoga Lamp**",
      )
    end

    # "nothing in it ran" is the pet's own line (Familiar::VoiceLines), one of
    # several per theme, so ask the table rather than pinning a phrasing.
    def gave_up?(body)
      Familiar::VoiceLines.lines_for(convo.familiar_theme, :ritual_empty).any? { |line| body.include?(line[:say]) }
    end

    def reply
      convo.messages.where("metadata->>'kind' = 'familiar_reply'").order(:created_at).last
    end

    describe "one that acts — the kiosk lamp" do
      let!(:spell) {
        user.spells.create!(
          name:             "HASS Light",
          attunement:       %(sigil("Action" TAB ["on" "off"]("on") BR "Target" TAB ["yoga_bedside"]("yoga_bedside"))::String),
          code:             "",
          enabled:          true,
          familiar_enabled: true,
        )
      }
      let(:markers) {
        [{ talent_name: :cast_sigil, payload: { name: "HASS Light", action: "on", target: "yoga_bedside" } }]
      }

      before do
        casting = instance_double(CastLog, result: "Turned on yoga_bedside")
        allow_any_instance_of(Spell).to receive(:execute).and_return(casting)
      end

      # The talent posts its own chip from inside `execute`; run_auto must not
      # stack a vaguer one under it.
      it "runs it, without giving up, leaving exactly the talent's own receipt", :aggregate_failures do
        expect_any_instance_of(Spell).to receive(:execute)
          .and_return(instance_double(CastLog, result: "Turned on yoga_bedside"))

        run(markers)

        expect(gave_up?(reply.body)).to be(false)
        expect(chips.count).to eq(1)
        expect(chips.last.body).to include("HASS Light")
      end
    end

    # A toggle's answer is the only way the person learns which way it went.
    describe "an answer the person needs" do
      let!(:spell) {
        user.spells.create!(
          name:             "Toggle Garage",
          attunement:       %(sigil("Direction" TAB ["open" "close" "toggle"])::String),
          code:             "",
          enabled:          true,
          familiar_enabled: true,
        )
      }
      let(:markers) {
        [{ talent_name: :cast_sigil, payload: { name: "Toggle Garage", direction: "toggle" } }]
      }

      def answering(text)
        allow_any_instance_of(Spell).to receive(:execute).and_return(instance_double(CastLog, result: text))
      end

      # Verbatim: the spell wrote a sentence for a person to read.
      it "says what the spell said, verbatim, on the ritual's own message", :aggregate_failures do
        answering("Closing the garage now. It takes a few seconds.")

        run(markers)

        expect(reply.body).to start_with("Lighting up **Yoga Lamp**")
        expect(reply.body).to end_with("Closing the garage now. It takes a few seconds.")
      end

      # Most talents return bookkeeping, not words. Nothing to add is not the same
      # as something to add that happens to be empty.
      it "leaves the line alone when the spell returned nothing" do
        answering("")

        run(markers)

        expect(reply.body).to eq("Lighting up **Yoga Lamp**")
      end
    end

    # The header exists so a step has something to hang under and so silence
    # doesn't read as nothing happening. Once the answer has said what happened,
    # that job is done.
    describe "a header the answer has already said" do
      let!(:spell) {
        user.spells.create!(
          name:             "Whisper Sound",
          attunement:       %(sigil("Sound" TAB String)::String),
          code:             "",
          enabled:          true,
          familiar_enabled: true,
        )
      }
      let(:markers) {
        [{ talent_name: :cast_sigil, payload: { name: "Whisper Sound", sound: "nap" } }]
      }

      def run_titled(body)
        allow_any_instance_of(Spell).to receive(:execute)
          .and_return(instance_double(CastLog, result: "Playing the nap sound on Whisper"))
        Familiar::ProposalBuilder.run_markers!(user: user, conversation: convo, markers: markers, body: body)
      end

      it "drops it, leaving the answer to speak" do
        run_titled("Whisper nap sound.")

        expect(reply.body).to eq("Playing the nap sound on Whisper")
      end

      # Only when it adds nothing. A header naming something the answer doesn't
      # is the line that tells them which ritual just went.
      it "keeps a header that says something of its own" do
        run_titled("Lighting up **Yoga Lamp**")

        expect(reply.body).to eq("Lighting up **Yoga Lamp**\n\nPlaying the nap sound on Whisper")
      end
    end

    # The half of the guard that was right, and has to stay right: with no model
    # turn there is nobody for a lookup to report to, and a chip saying a query
    # ran tells the person nothing they can act on.
    describe "one that only answers — a lookup" do
      let(:markers) { [{ talent_name: :check_weather, payload: {} }] }

      it "is still dropped, leaving no receipt behind", :aggregate_failures do
        run(markers)

        expect(gave_up?(reply.body)).to be(true)
        expect(chips.count).to eq(0)
      end
    end
  end
end
