require "rails_helper"

RSpec.describe "read_enchantment and shift_enchantment talents" do
  let(:user) { create(:user) }
  let(:ctx) { Familiar::TalentContext.new(user) }

  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
        enchantments: [
          { name: "sleep", forms: %w[awake napping] },
          { name: "volume", forms: %w[normal quiet] },
        ],
        shifts:       [
          { name: "nap_toggle", routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }] },
          { name: "quiet", routes: [{ from: "normal", to: "quiet" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
        ],
        signs:        [{ name: "settled", parts: [{ is: "awake" }, { is: "normal" }] }],
        timers:       [{ name: "wake", while: "napping", at: { from: "entered", amount: "nap_length" } }],
      },
    )
  }

  def at(clock)
    travel_to(Time.find_zone("America/Denver").parse("2026-12-09 #{clock}"))
  end

  def whisper(**opts)
    @whisper ||= Enchantments::Engine.create!(user, pet, "Whisper", **opts)
  end

  # The way a turn runs one: arguments checked against the schema, the
  # resolver, then the dispatch every tool call goes through.
  def call(talent_name, **args)
    talent = Familiar::Talents[talent_name]
    payload, errors = Familiar::Talents.validate_payload(talent, args, zone: Familiar::Day.zone(user))
    raise errors.join("; ") if errors.any?

    resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
    outcome = Familiar::Talents.dispatch(talent, resolved, ctx)
    raise outcome[:error] unless outcome[:ok]

    outcome[:data]
  end

  def sleep_state
    Instance.find(whisper.id).form_of(:sleep)
  end

  it "reads an instance by name, on their clock" do
    at("13:00")
    whisper(forms: { sleep: "napping" })
    at("13:20")

    read = call(:read_enchantment, instance: "whisper")

    expect(read[:enchantments]).to include(include(enchantment: "sleep", form: "napping", since: "1pm", for: "20m"))
    expect(read[:signs]).to include(sign: "settled", holds: false, since: "1pm")
    expect(read[:timers]).to include(include(timer: "wake", due: "3pm", in: "1h 40m"))
    expect(read[:traits]).to include(trait: "nap_length", is: "2h")
    expect(read[:shifts]).to include("nap_toggle: sleep napping → awake", "unquiet: moves nothing from here")
  end

  it "sends a shift and answers with where it moved" do
    at("13:00")
    whisper

    result = call(:shift_enchantment, instance: "Whisper", action: "shift", name: "nap_toggle")

    expect(result).to include(changed: true, did: "sent nap_toggle")
    expect(result[:now][:timers]).to include(include(timer: "wake", due: "3pm"))
    expect(sleep_state).to eq("napping")
  end

  it "says nothing moved when no route starts from where it is" do
    at("13:00")
    whisper

    result = call(:shift_enchantment, instance: "Whisper", action: "shift", name: "unquiet")

    expect(result[:changed]).to be(false)
    expect(result[:how]).to match(/Nothing changed/)
  end

  it "refuses a shift that is switched off, saying so rather than that nothing moved" do
    whisper
    definition = pet.reload.definition.deep_dup
    definition["shifts"].first["disabled"] = true
    pet.update!(definition: definition)

    nap = -> { call(:shift_enchantment, instance: "Whisper", action: "shift", name: "nap_toggle") }

    expect(&nap).to raise_error(/The shift nap_toggle is switched off on Pet/)
    expect(sleep_state).to eq("awake")
  end

  it "refuses a shift, a timer or an instance it doesn't have, naming the real ones" do
    whisper

    bark = -> { call(:shift_enchantment, instance: "Whisper", action: "shift", name: "bark") }
    dinner = -> { call(:shift_enchantment, instance: "Whisper", action: "skip_timer", name: "dinner") }

    expect(&bark).to raise_error(/no shift `bark`. Its shifts: nap_toggle, quiet, unquiet/)
    expect(&dinner).to raise_error(/no timer `dinner`. Its timers: wake/)
    expect { call(:read_enchantment, instance: "Fae") }.to raise_error(/called "Fae" - it tracks Whisper/)
    expect(sleep_state).to eq("awake")
  end

  it "moves a running timer later and earlier" do
    at("13:00")
    whisper(forms: { sleep: "napping" })

    later = call(:shift_enchantment, instance: "Whisper", action: "move_timer", name: "wake", minutes: 15)
    expect(later[:timer]).to include(due: "3:15pm")

    earlier = call(:shift_enchantment, instance: "Whisper", action: "move_timer", name: "wake", minutes: -30)
    expect(earlier[:timer]).to include(due: "2:45pm")
  end

  it "leaves a timer that isn't running alone, and says when it runs" do
    at("13:00")
    whisper

    result = call(:shift_enchantment, instance: "Whisper", action: "move_timer", name: "wake", minutes: 15)

    expect(result[:changed]).to be(false)
    expect(result[:how]).to match(/only runs while napping/)
  end

  it "is put back by a dispel" do
    at("13:00")
    whisper
    call(:shift_enchantment, instance: "Whisper", action: "shift", name: "nap_toggle")
    expect(sleep_state).to eq("napping")

    Dispel.call(user)

    expect(sleep_state).to eq("awake")
    expect(Instance.find(whisper.id).data["timers"]).not_to have_key("wake")
  end
end
