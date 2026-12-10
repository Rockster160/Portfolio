RSpec.describe StateMachines::Engine do
  let(:user) { create(:user) }
  let(:fired) { [] }

  let(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "fed_gap", type: "duration", default: "3h" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        machines: [
          { name: "sleep", states: %w[awake napping overnight] },
          { name: "place", states: %w[home gone] },
          { name: "food", states: %w[fed hungry] },
          { name: "volume", states: %w[normal quiet] },
        ],
        events:   [
          {
            name:     "nap_toggle",
            cooldown: "15s",
            routes:   [
              { from: "awake", to: "napping" },
              { from: "napping", to: "awake" },
              { from: "overnight", to: "awake" },
            ],
          },
          { name: "wake_up", routes: [{ from: "napping", to: "awake" }, { from: "overnight", to: "awake" }] },
          { name: "leave", routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }] },
          { name: "come_home", routes: [{ from: "gone", to: "home" }] },
          { name: "get_hungry", routes: [{ from: "fed", to: "hungry" }] },
          { name: "fed", routes: [{ from: "hungry", to: "fed" }, { from: "fed", to: "fed" }] },
          { name: "quiet", routes: [{ from: "normal", to: "quiet" }, { from: "quiet", to: "quiet" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
        ],
        checks:   [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ check: "around", held: "2m" }, { is: "normal" }] },
          { name: "wants_food", parts: [{ is: "hungry" }, { check: "around" }] },
        ],
        timers:   [
          { name: "wake", while: "napping", at: { from: "entered", amount: "nap_length" } },
          { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
          { name: "wake_ring", while: "napping", at: { from: "wake" }, every: "5m", only_when: "normal" },
          {
            name:  "get_hungry_at",
            while: "fed",
            send:  "get_hungry",
            at:    { from: "meal_times", gap: "fed_gap" },
          },
          { name: "hungry_alarm", while: "wants_food", at: { amount: "45m" }, every: "45m", only_when: "normal" },
          {
            name:  "quiet_ends",
            while: "quiet",
            send:  "unquiet",
            at:    { from: "quiet_until", fallback: { amount: "quiet_length" } },
          },
        ],
      },
    )
  }

  before do
    user.update!(timezone: "America/Denver") if user.respond_to?(:timezone=)
    allow(::Jil).to(receive(:trigger).and_wrap_original { |original, *args, **kwargs|
      fired << args[2].dup if args[1].to_s == "state-machine"
      original.call(*args, **kwargs)
    })
  end

  def whisper(**opts)
    @whisper ||= described_class.create!(user, pet, "Whisper", **opts)
  end

  def engine
    described_class.new(JilObject.find(whisper.id))
  end

  def at(clock)
    travel_to(Time.zone.parse("2026-12-09 #{clock}"))
  end

  def due(name)
    engine.timer_due(name)&.strftime("%H:%M")
  end

  def timers_fired
    fired.filter_map { |payload| payload["timer"] }
  end

  around do |example|
    Time.use_zone("America/Denver") { example.run }
  end

  it "routes events from where each machine is, and refuses ones with no route" do
    at("08:00")
    whisper
    expect(engine.fire!(:nap_toggle)).to be(true)
    expect(engine.state(:sleep)).to eq("napping")
    expect(engine.fire!(:come_home)).to be(false)
  end

  it "holds an event off for its cooldown" do
    at("08:00")
    whisper
    engine.fire!(:nap_toggle)
    at("08:00:10")
    expect(engine.fire!(:nap_toggle)).to be(false)
    expect(engine.state(:sleep)).to eq("napping")
    at("08:00:20")
    expect(engine.fire!(:nap_toggle)).to be(true)
  end

  it "fires on and off triggers carrying the whole instance" do
    at("08:00")
    whisper
    engine.fire!(:nap_toggle)
    off = fired.find { |payload| payload["off"] == "awake" }
    on = fired.find { |payload| payload["on"] == "napping" }
    expect(off).to include("instance" => "Whisper", "machine" => "sleep", "to" => "napping")
    expect(on).to include("event" => "nap_toggle", "place" => "home", "around" => false)
    expect(fired.find { |payload| payload["off"] == "around" }).to be_present
  end

  it "measures a timer from another, before it, and follows a changed value" do
    at("13:12")
    whisper
    engine.fire!(:nap_toggle)
    expect(due("wake")).to eq("15:12")
    expect(due("take_cover")).to eq("15:07")
    engine.set_value!(:nap_length, 90)
    expect(due("wake")).to eq("14:42")
    expect(due("take_cover")).to eq("14:37")
  end

  it "makes her hungry at the next meal at least fed_gap after she ate" do
    at("08:15")
    whisper
    engine.force!(:food, :fed)
    expect(engine.timer_due(:get_hungry_at)).to eq(Time.zone.parse("2026-12-09 19:00"))
    at("19:00")
    engine.refresh!
    expect(engine.state(:food)).to eq("hungry")
  end

  context "with the hungry alarm" do
    it "waits 45m from the later of hungry and around, then quiet holds it" do
      at("08:00")
      whisper(states: { sleep: "overnight", food: "fed" })
      at("09:00")
      engine.fire!(:get_hungry)
      at("09:30")
      engine.fire!(:wake_up)
      expect(due("hungry_alarm")).to eq("10:15")
      at("10:10")
      engine.fire!(:quiet)
      engine.set_value!(:quiet_until, Time.zone.parse("2026-12-09 10:40"))
      at("10:15")
      engine.refresh!
      expect(timers_fired).not_to include("hungry_alarm")
      at("10:40")
      engine.refresh!
      expect(engine.state(:volume)).to eq("normal")
      expect(timers_fired).to include("hungry_alarm")
      expect(due("hungry_alarm")).to eq("11:25")
    end

    it "counts from hungry when she was already up" do
      at("08:00")
      whisper(states: { food: "fed" })
      at("09:00")
      engine.fire!(:get_hungry)
      expect(due("hungry_alarm")).to eq("09:45")
      at("09:40")
      engine.fire!(:quiet)
      engine.set_value!(:quiet_until, Time.zone.parse("2026-12-09 10:10"))
      at("09:45")
      engine.refresh!
      at("10:10")
      engine.refresh!
      expect(timers_fired.count("hungry_alarm")).to eq(1)
    end

    it "stops once she is fed" do
      at("08:00")
      whisper(states: { food: "hungry" })
      engine.fire!(:fed)
      expect(engine.timer_due(:hungry_alarm)).to be_nil
    end
  end

  it "keeps ONE wake-up scheduled, at the next moment anything is due" do
    at("13:12")
    whisper
    engine.fire!(:nap_toggle)
    wakes = ScheduledTrigger.where(user: user, trigger: "state-machine-wake").not_started
    expect(wakes.count).to eq(1)
    expect(wakes.first.execute_at).to eq(Time.zone.parse("2026-12-09 15:07"))
  end

  it "fires a timer's event when it comes due" do
    at("10:00")
    whisper
    engine.set_value!(:quiet_until, Time.zone.parse("2026-12-09 10:30"))
    engine.fire!(:quiet)
    at("10:30")
    engine.refresh!
    expect(engine.state(:volume)).to eq("normal")
  end

  it "skips a scheduled time rather than delaying it" do
    at("08:15")
    whisper(states: { food: "fed" })
    engine.force!(:food, :fed)
    engine.skip_timer!(:get_hungry_at)
    expect(engine.timer_due(:get_hungry_at)).to eq(Time.zone.parse("2026-12-10 09:00"))
  end

  it "treats a held-for check as true only once the time has passed" do
    at("08:00")
    whisper(states: { sleep: "overnight" })
    engine.fire!(:wake_up)
    expect(engine.holds?(:around)).to be(true)
    expect(engine.holds?(:settled)).to be(false)
    at("08:02")
    engine.refresh!
    expect(engine.holds?(:settled)).to be(true)
  end

  it "fires changed once, after the whole chain, from the final state" do
    at("08:00")
    whisper
    fired.clear
    Jil::RefreshCoalescer.coalesce {
      engine.fire!(:nap_toggle)
      engine.fire!(:leave)
    }
    changed = fired.select { |payload| payload["changed"] }
    expect(changed.length).to eq(1)
    expect(changed.first).to include("sleep" => "awake", "place" => "gone")
  end

  it "brings an instance up without firing or sending anything for times already past" do
    at("10:00")
    whisper(states: { food: "fed", sleep: "napping" }, since: { food: "2026-12-08 19:05", sleep: "07:00" })
    expect(fired).to be_empty
    expect(engine.state(:food)).to eq("fed")
    expect(engine.timer_due(:get_hungry_at)).to eq(Time.zone.parse("2026-12-09 19:00"))
    expect(engine.timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 09:00"))
    at("10:01")
    engine.refresh!
    expect(fired).to be_empty
  end

  context "with a timer measured from a date value" do
    let(:dog) {
      user.jil_classes.create!(
        name:       "Dog",
        definition: {
          values:   [{ name: "last_door", type: "date" }],
          machines: [{ name: "sleep", states: %w[awake napping] }],
          timers:   [{ name: "potty", while: "awake", at: { from: "last_door", amount: "2h" } }],
        },
      )
    }

    it "starts over whenever the date moves, even after it went off" do
      at("08:00")
      rex = described_class.create!(user, dog, "Rex", values: { last_door: Time.zone.parse("2026-12-09 08:00") })
      dog_engine = -> { described_class.new(rex.reload) }
      expect(dog_engine.call.timer_due(:potty)).to eq(Time.zone.parse("2026-12-09 10:00"))
      at("10:00")
      dog_engine.call.refresh!
      expect(timers_fired).to eq(["potty"])
      at("10:30")
      dog_engine.call.set_value!(:last_door, Time.current)
      expect(dog_engine.call.timer_due(:potty)).to eq(Time.zone.parse("2026-12-09 12:30"))
    end
  end

  context "with another instance's state in a check" do
    let(:gate) {
      user.jil_classes.create!(
        name:       "Gate",
        kind:       :machine,
        definition: {
          machines: [{ states: %w[closed open] }],
          events:   [{ name: "open", routes: [{ from: "closed", to: "open" }] }],
        },
      )
    }

    it "looks again when that instance moves" do
      at("08:00")
      described_class.create!(user, gate, "LaundryGate")
      loose = described_class.create!(
        user, pet, "Whisper",
        definition: { checks: [{ name: "loose", parts: [{ check: "around" }, { instance: "LaundryGate", is: "open" }] }] }
      )
      described_class.new(JilObject.named(user, "LaundryGate")).fire!(:open)
      expect(described_class.new(loose.reload).holds?(:loose)).to be(true)
      expect(fired.find { |payload| payload["on"] == "loose" }).to include("instance" => "Whisper")
    end
  end
end
