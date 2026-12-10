require "rails_helper"

RSpec.describe "read_state and change_state tools" do
  let(:user) { create(:user) }
  let(:ctx) { Buddy::ToolContext.new(user) }

  let(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [{ name: "nap_length", type: "duration", default: "2h" }],
        machines: [
          { name: "sleep", states: %w[awake napping] },
          { name: "volume", states: %w[normal quiet] },
        ],
        events:   [
          { name: "nap_toggle", routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }] },
          { name: "quiet", routes: [{ from: "normal", to: "quiet" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
        ],
        checks:   [{ name: "settled", parts: [{ is: "awake" }, { is: "normal" }] }],
        timers:   [{ name: "wake", while: "napping", at: { from: "entered", amount: "nap_length" } }],
      },
    )
  }

  def at(clock)
    travel_to(Time.find_zone("America/Denver").parse("2026-12-09 #{clock}"))
  end

  def whisper(**opts)
    @whisper ||= StateMachines::Engine.create!(user, pet, "Whisper", **opts)
  end

  # The way a turn runs one: arguments checked against the schema, the
  # resolver, then the dispatch every tool call goes through.
  def call(tool_name, **args)
    tool = Buddy::Tools[tool_name]
    payload, errors = Buddy::Tools.validate_payload(tool, args, zone: Buddy::Day.zone(user))
    raise errors.join("; ") if errors.any?

    resolved = payload.merge(tool[:confirm].call(payload, ctx)[:resolved])
    outcome = Buddy::Tools.dispatch(tool, resolved, ctx)
    raise outcome[:error] unless outcome[:ok]

    outcome[:data]
  end

  def sleep_state
    JilObject.find(whisper.id).state_of(:sleep)
  end

  it "reads an instance by name, on their clock" do
    at("13:00")
    whisper(states: { sleep: "napping" })
    at("13:20")

    read = call(:read_state, instance: "whisper")

    expect(read[:states]).to include(include(machine: "sleep", state: "napping", since: "1pm", for: "20m"))
    expect(read[:checks]).to include(check: "settled", holds: false, since: "1pm")
    expect(read[:timers]).to include(include(timer: "wake", due: "3pm", in: "1h 40m"))
    expect(read[:values]).to include(value: "nap_length", is: "2h")
    expect(read[:events]).to include("nap_toggle: sleep napping → awake", "unquiet: moves nothing from here")
  end

  it "sends an event and answers with where it moved" do
    at("13:00")
    whisper

    result = call(:change_state, instance: "Whisper", action: "event", name: "nap_toggle")

    expect(result).to include(changed: true, did: "sent nap_toggle")
    expect(result[:now][:timers]).to include(include(timer: "wake", due: "3pm"))
    expect(sleep_state).to eq("napping")
  end

  it "says nothing moved when no route starts from where it is" do
    at("13:00")
    whisper

    result = call(:change_state, instance: "Whisper", action: "event", name: "unquiet")

    expect(result[:changed]).to be(false)
    expect(result[:how]).to match(/Nothing changed/)
  end

  it "refuses an event that is switched off, saying so rather than that nothing moved" do
    whisper
    definition = pet.reload.definition.deep_dup
    definition["events"].first["disabled"] = true
    pet.update!(definition: definition)

    nap = -> { call(:change_state, instance: "Whisper", action: "event", name: "nap_toggle") }

    expect(&nap).to raise_error(/The event nap_toggle is switched off on Pet/)
    expect(sleep_state).to eq("awake")
  end

  it "refuses an event, a timer or an instance it doesn't have, naming the real ones" do
    whisper

    bark = -> { call(:change_state, instance: "Whisper", action: "event", name: "bark") }
    dinner = -> { call(:change_state, instance: "Whisper", action: "skip_timer", name: "dinner") }

    expect(&bark).to raise_error(/no event `bark`. Its events: nap_toggle, quiet, unquiet/)
    expect(&dinner).to raise_error(/no timer `dinner`. Its timers: wake/)
    expect { call(:read_state, instance: "Fae") }.to raise_error(/called "Fae" - it tracks Whisper/)
    expect(sleep_state).to eq("awake")
  end

  it "moves a running timer later and earlier" do
    at("13:00")
    whisper(states: { sleep: "napping" })

    later = call(:change_state, instance: "Whisper", action: "move_timer", name: "wake", minutes: 15)
    expect(later[:timer]).to include(due: "3:15pm")

    earlier = call(:change_state, instance: "Whisper", action: "move_timer", name: "wake", minutes: -30)
    expect(earlier[:timer]).to include(due: "2:45pm")
  end

  it "leaves a timer that isn't running alone, and says when it runs" do
    at("13:00")
    whisper

    result = call(:change_state, instance: "Whisper", action: "move_timer", name: "wake", minutes: 15)

    expect(result[:changed]).to be(false)
    expect(result[:how]).to match(/only runs while napping/)
  end

  it "is put back by undo" do
    at("13:00")
    whisper
    call(:change_state, instance: "Whisper", action: "event", name: "nap_toggle")
    expect(sleep_state).to eq("napping")

    Undo.call(user)

    expect(sleep_state).to eq("awake")
    expect(JilObject.find(whisper.id).data["timers"]).not_to have_key("wake")
  end
end
