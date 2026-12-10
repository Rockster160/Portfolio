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

  let(:toggle) {
    { name: "toggle", routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }] }
  }
  let(:napper) {
    define(
      "Napper",
      machines: [{ name: "sleep", states: %w[awake napping] }],
      events:   [toggle],
      timers:   [
        { name: "wake", while: "napping", at: { amount: "2h" } },
        { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
      ],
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
    expect(wakes.first.name).to eq("Whisper: Take Cover")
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

    it "looks again when that instance is deleted" do
      at("08:00")
      gate_object = described_class.create!(user, gate, "LaundryGate")
      loose = described_class.create!(
        user, pet, "Whisper",
        definition: { checks: [{ name: "loose", parts: [{ instance: "LaundryGate", is: "open" }] }] }
      )
      described_class.new(gate_object).fire!(:open)
      described_class.new(gate_object.reload).destroy!
      expect(described_class.new(loose.reload).holds?(:loose)).to be(false)
    end
  end

  def define(name, **definition)
    user.jil_classes.create!(name: name, definition: definition)
  end

  def instance(klass, name, **opts)
    described_class.create!(user, klass, name, **opts)
  end

  def live(object)
    described_class.new(JilObject.find(object.id))
  end

  def wakes
    ScheduledTrigger.where(user: user, trigger: "state-machine-wake").not_started
  end

  context "when undone" do
    it "puts the whole instance back, wake-up and all" do
      at("08:00")
      pup = instance(napper, "Pup")
      at("08:05")
      Interaction.open(user, source: :app, label: "Nap") { live(pup).fire!(:toggle) }
      at("08:06")
      Undo.call(user)
      expect(live(pup).state(:sleep)).to eq("awake")
      expect(live(pup).object.data["timers"]).to be_empty
      expect(wakes).to be_empty
    end

    it "takes away an instance the undone run made, with its wake-up" do
      at("08:00")
      Interaction.open(user, source: :app, label: "Make Pup") {
        instance(napper, "Pup", states: { sleep: "napping" })
      }
      expect(wakes.count).to eq(1)
      Undo.call(user)
      expect(JilObject.named(user, "Pup")).to be_nil
      expect(wakes).to be_empty
    end

    it "leaves instances matching their class when the class edit is undone" do
      at("08:00")
      pup = instance(napper, "Pup")
      Interaction.open(user, source: :app, label: "Edit Napper") {
        definition = napper.definition.deep_dup
        definition["machines"] << { "name" => "place", "states" => [{ "name" => "home" }] }
        napper.update!(definition: definition)
      }
      Undo.call(user)
      expect(live(pup).state(:place)).to eq("home")
    end

    it "plans a new wake-up when the one it remembers is gone" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).fire!(:toggle)
      wakes.delete_all
      live(pup).refresh!
      expect(wakes.pluck(:execute_at)).to eq([Time.zone.parse("2026-12-09 09:55")])
    end
  end

  context "when the class changes under an instance" do
    it "keeps moving after the class gains a machine with no states yet" do
      at("08:00")
      pup = instance(napper, "Pup")
      definition = napper.definition.deep_dup
      definition["machines"] << { "name" => "place", "states" => [] }
      napper.update!(definition: definition)
      expect(live(pup).fire!(:toggle)).to be(true)
      expect(live(pup).state(:sleep)).to eq("napping")
    end

    it "starts a machine the class gained, and plans its timers again, firing nothing" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).fire!(:toggle)
      fired.clear
      definition = napper.definition.deep_dup
      definition["machines"] << { "name" => "place", "states" => [{ "name" => "home" }, { "name" => "gone" }] }
      definition["timers"][0]["at"]["amount"] = 3_600
      napper.update!(definition: definition)
      expect(live(pup).state(:place)).to eq("home")
      expect(live(pup).timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 09:00"))
      expect(wakes.pluck(:execute_at)).to eq([Time.zone.parse("2026-12-09 08:55")])
      expect(fired).to be_empty
    end

    it "carries a rename into an instance's own checks, and refuses a change that would strand one" do
      at("08:00")
      pup = instance(napper, "Pup", definition: { checks: [{ name: "dozing", parts: [{ is: "napping" }] }] })
      renamed = JilClasses::Rename.call(napper.definition, kind: :state, from: "napping", to: "asleep")
      napper.edit_instances { |extension|
        JilClasses::Rename.call(extension, kind: :state, from: "napping", to: "asleep")
      }
      napper.update!(definition: renamed)
      live(pup).fire!(:toggle)
      expect(live(pup).holds?(:dozing)).to be(true)

      bare = napper.reload.definition.deep_dup
      bare["machines"][0]["states"].pop
      bare["events"] = []
      bare["timers"] = []
      expect(napper.update(definition: bare)).to be(false)
      expect(napper.errors.full_messages).to include(a_string_including("Pup:", "asleep"))
    end
  end

  context "with a repeat measured by a value" do
    let(:bell) {
      define(
        "Bell",
        values:   [{ name: "gap", type: "duration" }],
        machines: [{ name: "power", states: %w[idle live] }],
        events:   [{ name: "start", routes: [{ from: "idle", to: "live" }] }],
        timers:   [{ name: "ring", while: "live", at: { amount: "1m" }, every: "gap" }],
      )
    }

    it "goes off once while the value is empty or too short" do
      at("08:00")
      ding = instance(bell, "Ding")
      live(ding).fire!(:start)
      at("08:01")
      live(ding).refresh!
      expect(timers_fired).to eq(["ring"])
      live(ding).set_value!(:gap, "0")
      at("08:02")
      live(ding).refresh!
      expect(timers_fired).to eq(["ring"])
    end

    it "refuses a negative length" do
      ding = instance(bell, "Ding")
      expect { live(ding).set_value!(:gap, "-5m") }.to raise_error(StateMachines::Error, /negative/)
    end
  end

  context "when a timer another is measured from moves" do
    it "doesn't fire a dependent again when its new time is already past" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).fire!(:toggle)
      at("09:55")
      live(pup).refresh!
      at("09:57")
      live(pup).move_timer!(:wake, -15 * 60)
      expect(timers_fired).to eq(%w[take_cover wake])
    end

    it "refuses to restart the dependent, naming the timer to restart" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).fire!(:toggle)
      expect { live(pup).restart_timer!(:take_cover) }.to raise_error(
        StateMachines::Error, "take_cover is measured from wake; restart wake instead"
      )
    end
  end

  context "when skipping" do
    let(:chime) {
      define(
        "Chime",
        values:   [{ name: "meals", type: "schedule", default: "09:00 12:00 17:00" }],
        machines: [{ name: "sleep", states: %w[awake napping] }, { name: "food", states: %w[fed hungry] }],
        events:   [toggle, { name: "eat", routes: [{ from: "hungry", to: "fed" }] }],
        timers:   [
          { name: "wake", while: "napping", at: { amount: "1h" } },
          { name: "ring", while: "napping", at: { amount: "5m" }, every: "5m" },
          { name: "meal", while: "fed", at: { from: "meals" } },
        ],
      )
    }

    it "passes over the first time of a timer that isn't running yet" do
      at("08:00")
      kit = instance(chime, "Kit")
      live(kit).skip_timer!(:wake)
      live(kit).fire!(:toggle)
      at("09:00")
      live(kit).refresh!
      expect(timers_fired).not_to include("wake")
    end

    it "passes over the next repeat only" do
      at("08:00")
      kit = instance(chime, "Kit")
      live(kit).fire!(:toggle)
      at("08:05")
      live(kit).refresh!
      live(kit).skip_timer!(:ring)
      expect(live(kit).timer_due(:ring)).to eq(Time.zone.parse("2026-12-09 08:15"))
      at("08:15")
      live(kit).refresh!
      expect(timers_fired.count("ring")).to eq(2)
    end

    it "passes over the next slot of a schedule that already went off, adding no fire" do
      at("07:00")
      kit = instance(chime, "Kit", states: { food: "hungry" })
      live(kit).fire!(:eat)
      at("09:00")
      live(kit).refresh!
      at("10:00")
      live(kit).skip_timer!(:meal)
      at("12:00")
      live(kit).refresh!
      expect(timers_fired.count("meal")).to eq(1)
    end
  end

  context "with schedule slots" do
    let(:hen) {
      define(
        "Hen",
        values:   [{ name: "meals", type: "schedule", default: "19:00" }],
        machines: [{ name: "food", states: %w[fed hungry] }],
        events:   [{ name: "eat", routes: [{ from: "hungry", to: "fed" }] }],
        timers:   [{ name: "meal", while: "fed", at: { from: "meals", gap: "1h" } }],
      )
    }

    it "never fires a slot already behind it when the schedule changes" do
      at("07:00")
      clucky = instance(hen, "Clucky", states: { food: "hungry" })
      live(clucky).fire!(:eat)
      at("12:00")
      live(clucky).set_value!(:meals, "09:00 19:00")
      expect(timers_fired).to be_empty
      expect(live(clucky).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 19:00"))
    end

    it "comes up long after it was fed on the next slot from now" do
      at("08:00")
      clucky = instance(hen, "Clucky", states: { food: "fed" }, since: { food: "2026-11-20 07:00" })
      expect(live(clucky).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 19:00"))
      at("08:01")
      live(clucky).refresh!
      expect(timers_fired).to be_empty
    end

    it "refuses a time of day that doesn't exist" do
      clucky = instance(hen, "Clucky", states: { food: "hungry" })
      expect { live(clucky).set_value!(:meals, "25:00") }.to raise_error(StateMachines::Error, /25:00/)
      expect { live(clucky).set_value!(:meals, "noon") }.to raise_error(StateMachines::Error, /noon/)
    end
  end

  context "with a timer held back until a check holds" do
    let(:sitter) {
      define(
        "Sitter",
        values:   [{ name: "nap_times", type: "schedule", default: "12:00" }],
        machines: [{ name: "sleep", states: %w[awake napping] }, { name: "place", states: %w[home gone] }],
        events:   [
          { name: "leave", routes: [{ from: "home", to: "gone" }] },
          { name: "come_home", routes: [{ from: "gone", to: "home" }] },
        ],
        checks:   [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ check: "around", held: "2m" }] },
        ],
        timers:   [{ name: "nap_due", while: "awake", at: { from: "nap_times" }, only_when: "settled" }],
      )
    }

    it "gives the moment it will go off once only time stands in the way" do
      at("10:00")
      pup = instance(sitter, "Pup")
      live(pup).fire!(:leave)
      at("12:30")
      live(pup).refresh!
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 12:00"))
      at("13:00")
      live(pup).fire!(:come_home)
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 13:02"))
      expect(live(pup).view[:timers].first).to include(waiting: true, due: "2026-12-09T20:02:00.000Z")
      expect(wakes.pluck(:name, :execute_at)).to eq([["Pup: Nap Due", Time.zone.parse("2026-12-09 13:02")]])
      expect(timers_fired).to be_empty
      at("13:02")
      live(pup).refresh!
      expect(timers_fired).to eq(["nap_due"])
    end

    it "forgets the moment when what it waited on stops" do
      at("10:00")
      pup = instance(sitter, "Pup")
      live(pup).fire!(:leave)
      at("13:00")
      live(pup).fire!(:come_home)
      at("13:01")
      live(pup).fire!(:leave)
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 12:00"))
    end
  end

  context "when a timer or event is switched off" do
    def switch(klass, kind, name, disabled)
      definition = klass.reload.definition.deep_dup
      definition[kind].find { |item| item["name"] == name }["disabled"] = disabled
      klass.update!(definition: definition)
    end

    it "keeps `disabled` only when it is switched off" do
      switch(napper, "timers", "wake", true)
      expect(napper.reload.definition["timers"].pluck("disabled")).to eq([true, nil])
      switch(napper, "timers", "wake", false)
      expect(napper.reload.definition["timers"].first).not_to have_key("disabled")
    end

    it "drops the timer, and the ones measured from it, straight away" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).fire!(:toggle)
      expect(wakes.pluck(:name)).to eq(["Pup: Take Cover"])
      switch(napper, "timers", "wake", true)
      expect(live(pup).timer_due(:wake)).to be_nil
      expect(live(pup).timer_due(:take_cover)).to be_nil
      expect(wakes).to be_empty
      at("10:30")
      live(pup).refresh!
      expect(timers_fired).to be_empty
    end

    it "starts the timer again from the state's start once switched back on" do
      at("08:00")
      pup = instance(napper, "Pup")
      switch(napper, "timers", "wake", true)
      live(pup).fire!(:toggle)
      at("09:00")
      switch(napper, "timers", "wake", false)
      expect(live(pup).timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 10:00"))
    end

    it "sends nothing when the event is off, and can't be sent from the page" do
      at("08:00")
      pup = instance(napper, "Pup")
      switch(napper, "events", "toggle", true)
      expect(live(pup).fire!(:toggle)).to be(false)
      expect(live(pup).state(:sleep)).to eq("awake")
      expect(live(pup).view[:events]).to eq([{ name: "toggle", ready: false, disabled: true }])
      switch(napper, "events", "toggle", false)
      expect(live(pup).fire!(:toggle)).to be(true)
    end
  end

  context "with a timer at each time on a schedule" do
    let(:patient) {
      define(
        "Patient",
        values:   [{ name: "check_ins", type: "schedule", default: "09:00 21:00" }],
        machines: [{ name: "health", states: %w[well sick] }],
        events:   [
          { name: "fall_ill", routes: [{ from: "well", to: "sick" }] },
          { name: "recover", routes: [{ from: "sick", to: "well" }] },
        ],
        timers:   [
          { name: "check_in", while: "sick", at: { from: "check_ins" }, each_slot: true },
          { name: "heads_up", while: "sick", at: { from: "check_ins", sign: "-", amount: "15m" }, each_slot: true },
        ],
      )
    }

    def on(day, clock)
      travel_to(Time.zone.parse("#{day} #{clock}"))
    end

    def sick_patient
      @sick_patient ||= instance(patient, "Bo").tap { |bo| live(bo).fire!(:fall_ill) }
    end

    it "goes off at every slot, across days" do
      on("2026-12-09", "08:00")
      sick_patient
      [["2026-12-09", "09:00"], ["2026-12-09", "21:00"], ["2026-12-10", "09:00"]].each { |day, clock|
        on(day, clock)
        live(sick_patient).refresh!
      }
      expect(timers_fired.count("check_in")).to eq(3)
      expect(live(sick_patient).timer_due(:check_in)).to eq(Time.zone.parse("2026-12-10 21:00"))
    end

    it "stays on the local time across a DST change" do
      on("2027-03-13", "08:00")
      sick_patient
      on("2027-03-13", "09:00")
      live(sick_patient).refresh!
      on("2027-03-13", "21:00")
      live(sick_patient).refresh!
      due = live(sick_patient).timer_due(:check_in)
      expect(due).to eq(Time.zone.parse("2027-03-14 09:00"))
      expect(due.strftime("%H:%M %:z")).to eq("09:00 -06:00")
    end

    it "skips only the next slot" do
      on("2026-12-09", "08:00")
      sick_patient
      on("2026-12-09", "09:00")
      live(sick_patient).refresh!
      live(sick_patient).skip_timer!(:check_in)
      expect(live(sick_patient).timer_due(:check_in)).to eq(Time.zone.parse("2026-12-10 09:00"))
      on("2026-12-10", "09:00")
      live(sick_patient).refresh!
      expect(timers_fired.count("check_in")).to eq(2)
      expect(live(sick_patient).timer_due(:check_in)).to eq(Time.zone.parse("2026-12-10 21:00"))
    end

    it "goes off its offset before each slot" do
      on("2026-12-09", "08:00")
      sick_patient
      expect(live(sick_patient).timer_due(:heads_up)).to eq(Time.zone.parse("2026-12-09 08:45"))
      on("2026-12-09", "08:45")
      live(sick_patient).refresh!
      expect(timers_fired).to eq(["heads_up"])
      expect(live(sick_patient).timer_due(:heads_up)).to eq(Time.zone.parse("2026-12-09 20:45"))
    end

    it "stops once it is no longer armed" do
      on("2026-12-09", "08:00")
      sick_patient
      on("2026-12-09", "09:00")
      live(sick_patient).refresh!
      live(sick_patient).fire!(:recover)
      expect(live(sick_patient).timer_due(:check_in)).to be_nil
      on("2026-12-09", "21:00")
      live(sick_patient).refresh!
      expect(timers_fired.count("check_in")).to eq(1)
    end

    it "is refused on a timer that isn't measured from a schedule, or that also repeats" do
      definition = StateMachines::Definition.normalize(
        {
          values:   [{ name: "check_ins", type: "schedule", default: "09:00" }],
          machines: [{ name: "health", states: %w[well sick] }],
          timers:   [
            { name: "nag", while: "sick", at: { amount: "1h" }, each_slot: true },
            { name: "pester", while: "sick", at: { from: "check_ins" }, each_slot: "1", every: "1h" },
          ],
        },
        kind: :standard,
      )
      expect(definition["timers"].pluck("each_slot")).to eq([true, true])
      expect(StateMachines::Definition.new(definition).errors).to include(
        a_string_including("Timer `nag` goes off at each time"),
        a_string_including("Timer `pester` can't both repeat"),
      )
    end
  end

  context "when changed is sent" do
    it "stops a listener that changes its own instance at the depth limit" do
      at("08:00")
      pup = instance(napper, "Pup")
      rounds = 0
      allow(::Jil).to(receive(:trigger).and_wrap_original { |original, *args, **kwargs|
        if args[2].is_a?(Hash) && args[2]["changed"]
          rounds += 1
          raise "never stopped" if rounds > 40

          live(pup).fire!(:toggle)
        end
        original.call(*args, **kwargs)
      })
      allow(::Jil::Errors).to receive(:report)
      live(pup).fire!(:toggle)
      expect(rounds).to be <= described_class::MAX_DEPTH
      expect(::Jil::Errors).to have_received(:report).with(an_instance_of(StateMachines::Error))
    end

    it "isn't sent when only the wake-up moved" do
      klass = define(
        "Watcher",
        machines: [{ name: "sleep", states: %w[awake napping] }, { name: "volume", states: %w[normal quiet] }],
        checks:   [{ name: "settled", parts: [{ is: "awake", held: "2m" }, { is: "normal" }] }],
      )
      at("08:00")
      cat = instance(klass, "Cat", states: { volume: "quiet" })
      fired.clear
      at("08:02")
      live(cat).refresh!
      expect(fired).to be_empty
    end
  end
end
