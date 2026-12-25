RSpec.describe Enchantments::Engine do
  let(:user) { create(:user) }
  let(:fired) { [] }

  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "fed_gap", type: "duration", default: "3h" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        enchantments: [
          { name: "sleep", forms: %w[awake napping overnight] },
          { name: "place", forms: %w[home gone] },
          { name: "food", forms: %w[fed hungry] },
          { name: "volume", forms: %w[normal quiet] },
        ],
        shifts:       [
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
        signs:        [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ sign: "around", held: "2m" }, { is: "normal" }] },
          { name: "wants_food", parts: [{ is: "hungry" }, { sign: "around" }] },
        ],
        timers:       [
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
      enchantments: [{ name: "sleep", forms: %w[awake napping] }],
      shifts:       [toggle],
      timers:       [
        { name: "wake", while: "napping", at: { amount: "2h" } },
        { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
      ],
    )
  }

  before do
    user.update!(timezone: "America/Denver") if user.respond_to?(:timezone=)
    allow(::Arcana).to(receive(:invoke).and_wrap_original { |original, *args, **kwargs|
      fired << args[2].dup if args[1].to_s == "enchantment"
      original.call(*args, **kwargs)
    })
  end

  def whisper(**opts)
    @whisper ||= described_class.create!(user, pet, "Whisper", **opts)
  end

  def engine
    described_class.new(Instance.find(whisper.id))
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

  it "routes shifts from where each enchantment is, and refuses ones with no route" do
    at("08:00")
    whisper
    expect(engine.shift!(:nap_toggle)).to be(true)
    expect(engine.current_form(:sleep)).to eq("napping")
    expect(engine.shift!(:come_home)).to be(false)
  end

  it "holds a shift off for its cooldown" do
    at("08:00")
    whisper
    engine.shift!(:nap_toggle)
    at("08:00:10")
    expect(engine.shift!(:nap_toggle)).to be(false)
    expect(engine.current_form(:sleep)).to eq("napping")
    at("08:00:20")
    expect(engine.shift!(:nap_toggle)).to be(true)
  end

  it "invokes on and off carrying the whole instance" do
    at("08:00")
    whisper
    engine.shift!(:nap_toggle)
    off = fired.find { |payload| payload["off"] == "awake" }
    on = fired.find { |payload| payload["on"] == "napping" }
    expect(off).to include(
      "instance"    => "Whisper",
      "archetype"   => "Pet",
      "enchantment" => "sleep",
      "to"          => "napping",
    )
    expect(on).to include("shift" => "nap_toggle", "place" => "home", "around" => false)
    expect(fired.find { |payload| payload["off"] == "around" }).to be_present
  end

  it "measures a timer from another, before it, and follows a changed trait" do
    at("13:12")
    whisper
    engine.shift!(:nap_toggle)
    expect(due("wake")).to eq("15:12")
    expect(due("take_cover")).to eq("15:07")
    engine.set_trait!(:nap_length, 90)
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
    expect(engine.current_form(:food)).to eq("hungry")
  end

  context "with the hungry alarm" do
    it "waits 45m from the later of hungry and around, then quiet holds it" do
      at("08:00")
      whisper(forms: { sleep: "overnight", food: "fed" })
      at("09:00")
      engine.shift!(:get_hungry)
      at("09:30")
      engine.shift!(:wake_up)
      expect(due("hungry_alarm")).to eq("10:15")
      at("10:10")
      engine.shift!(:quiet)
      engine.set_trait!(:quiet_until, Time.zone.parse("2026-12-09 10:40"))
      at("10:15")
      engine.refresh!
      expect(timers_fired).not_to include("hungry_alarm")
      at("10:40")
      engine.refresh!
      expect(engine.current_form(:volume)).to eq("normal")
      expect(timers_fired).to include("hungry_alarm")
      expect(due("hungry_alarm")).to eq("11:25")
    end

    it "counts from hungry when she was already up" do
      at("08:00")
      whisper(forms: { food: "fed" })
      at("09:00")
      engine.shift!(:get_hungry)
      expect(due("hungry_alarm")).to eq("09:45")
      at("09:40")
      engine.shift!(:quiet)
      engine.set_trait!(:quiet_until, Time.zone.parse("2026-12-09 10:10"))
      at("09:45")
      engine.refresh!
      at("10:10")
      engine.refresh!
      expect(timers_fired.count("hungry_alarm")).to eq(1)
    end

    it "stops once she is fed" do
      at("08:00")
      whisper(forms: { food: "hungry" })
      engine.shift!(:fed)
      expect(engine.timer_due(:hungry_alarm)).to be_nil
    end
  end

  it "stores where it stands under forms, signs and traits" do
    at("08:00")
    whisper
    engine.set_trait!(:nap_length, 90)
    data = Instance.find(whisper.id).data
    expect(data.dig("forms", "sleep", "form")).to eq("awake")
    expect(data.dig("signs", "around", "holds")).to be(true)
    expect(data.dig("traits", "nap_length")).to eq(5_400)
    expect(data.keys).not_to include("states", "checks", "values")
  end

  it "keeps ONE wake-up scheduled, at the next moment anything is due" do
    at("13:12")
    whisper
    engine.shift!(:nap_toggle)
    wakes = Vow.where(user: user, invoke: "enchantment-wake").not_started
    expect(wakes.count).to eq(1)
    expect(wakes.first.execute_at).to eq(Time.zone.parse("2026-12-09 15:07"))
    expect(wakes.first.name).to eq("Whisper: Take Cover")
  end

  it "sends a timer's shift when it comes due" do
    at("10:00")
    whisper
    engine.set_trait!(:quiet_until, Time.zone.parse("2026-12-09 10:30"))
    engine.shift!(:quiet)
    at("10:30")
    engine.refresh!
    expect(engine.current_form(:volume)).to eq("normal")
  end

  it "skips a scheduled time rather than delaying it" do
    at("08:15")
    whisper(forms: { food: "fed" })
    engine.force!(:food, :fed)
    engine.skip_timer!(:get_hungry_at)
    expect(engine.timer_due(:get_hungry_at)).to eq(Time.zone.parse("2026-12-10 09:00"))
  end

  it "treats a held-for sign as true only once the time has passed" do
    at("08:00")
    whisper(forms: { sleep: "overnight" })
    engine.shift!(:wake_up)
    expect(engine.holds?(:around)).to be(true)
    expect(engine.holds?(:settled)).to be(false)
    at("08:02")
    engine.refresh!
    expect(engine.holds?(:settled)).to be(true)
  end

  it "invokes changed once, after the whole chain, from the final forms" do
    at("08:00")
    whisper
    fired.clear
    Arcana::RefreshCoalescer.coalesce {
      engine.shift!(:nap_toggle)
      engine.shift!(:leave)
    }
    changed = fired.select { |payload| payload["changed"] }
    expect(changed.length).to eq(1)
    expect(changed.first).to include("sleep" => "awake", "place" => "gone")
  end

  it "brings an instance up without firing or sending anything for times already past" do
    at("10:00")
    whisper(forms: { food: "fed", sleep: "napping" }, since: { food: "2026-12-08 19:05", sleep: "07:00" })
    expect(fired).to be_empty
    expect(engine.current_form(:food)).to eq("fed")
    expect(engine.timer_due(:get_hungry_at)).to eq(Time.zone.parse("2026-12-09 19:00"))
    expect(engine.timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 09:00"))
    at("10:01")
    engine.refresh!
    expect(fired).to be_empty
  end

  context "with a timer measured from a date trait" do
    let(:dog) {
      user.archetypes.create!(
        name:       "Dog",
        definition: {
          traits:       [{ name: "last_door", type: "date" }],
          enchantments: [{ name: "sleep", forms: %w[awake napping] }],
          timers:       [{ name: "potty", while: "awake", at: { from: "last_door", amount: "2h" } }],
        },
      )
    }

    it "starts over whenever the date moves, even after it went off" do
      at("08:00")
      rex = described_class.create!(user, dog, "Rex", traits: { last_door: Time.zone.parse("2026-12-09 08:00") })
      dog_engine = -> { described_class.new(rex.reload) }
      expect(dog_engine.call.timer_due(:potty)).to eq(Time.zone.parse("2026-12-09 10:00"))
      at("10:00")
      dog_engine.call.refresh!
      expect(timers_fired).to eq(["potty"])
      at("10:30")
      dog_engine.call.set_trait!(:last_door, Time.current)
      expect(dog_engine.call.timer_due(:potty)).to eq(Time.zone.parse("2026-12-09 12:30"))
    end
  end

  context "with another instance's form in a sign" do
    let(:gate) {
      user.archetypes.create!(
        name:       "Gate",
        kind:       :enchantment,
        definition: {
          enchantments: [{ forms: %w[closed open] }],
          shifts:       [{ name: "open", routes: [{ from: "closed", to: "open" }] }],
        },
      )
    }

    it "looks again when that instance moves" do
      at("08:00")
      described_class.create!(user, gate, "LaundryGate")
      loose = described_class.create!(
        user, pet, "Whisper",
        definition: { signs: [{ name: "loose", parts: [{ sign: "around" }, { instance: "LaundryGate", is: "open" }] }] }
      )
      described_class.new(Instance.named(user, "LaundryGate")).shift!(:open)
      expect(described_class.new(loose.reload).holds?(:loose)).to be(true)
      expect(fired.find { |payload| payload["on"] == "loose" }).to include("instance" => "Whisper")
    end

    it "looks again when that instance is deleted" do
      at("08:00")
      gate_object = described_class.create!(user, gate, "LaundryGate")
      loose = described_class.create!(
        user, pet, "Whisper",
        definition: { signs: [{ name: "loose", parts: [{ instance: "LaundryGate", is: "open" }] }] }
      )
      described_class.new(gate_object).shift!(:open)
      described_class.new(gate_object.reload).destroy!
      expect(described_class.new(loose.reload).holds?(:loose)).to be(false)
    end
  end

  def define(name, **definition)
    user.archetypes.create!(name: name, definition: definition)
  end

  def instance(archetype, name, **opts)
    described_class.create!(user, archetype, name, **opts)
  end

  def live(object)
    described_class.new(Instance.find(object.id))
  end

  def wakes
    Vow.where(user: user, invoke: "enchantment-wake").not_started
  end

  context "when dispelled" do
    it "puts the whole instance back, wake-up and all" do
      at("08:00")
      pup = instance(napper, "Pup")
      at("08:05")
      Interaction.open(user, source: :app, label: "Nap") { live(pup).shift!(:toggle) }
      at("08:06")
      Dispel.call(user)
      expect(live(pup).current_form(:sleep)).to eq("awake")
      expect(live(pup).object.data["timers"]).to be_empty
      expect(wakes).to be_empty
    end

    it "takes away an instance the dispelled run made, with its wake-up" do
      at("08:00")
      Interaction.open(user, source: :app, label: "Make Pup") {
        instance(napper, "Pup", forms: { sleep: "napping" })
      }
      expect(wakes.count).to eq(1)
      Dispel.call(user)
      expect(Instance.named(user, "Pup")).to be_nil
      expect(wakes).to be_empty
    end

    it "leaves instances matching their archetype when the archetype edit is dispelled" do
      at("08:00")
      pup = instance(napper, "Pup")
      Interaction.open(user, source: :app, label: "Edit Napper") {
        definition = napper.definition.deep_dup
        definition["enchantments"] << { "name" => "place", "forms" => [{ "name" => "home" }] }
        napper.update!(definition: definition)
      }
      Dispel.call(user)
      expect(live(pup).current_form(:place)).to eq("home")
    end

    it "plans a new wake-up when the one it remembers is gone" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).shift!(:toggle)
      wakes.delete_all
      live(pup).refresh!
      expect(wakes.pluck(:execute_at)).to eq([Time.zone.parse("2026-12-09 09:55")])
    end
  end

  context "when the archetype changes under an instance" do
    it "keeps moving after the archetype gains an enchantment with no forms yet" do
      at("08:00")
      pup = instance(napper, "Pup")
      definition = napper.definition.deep_dup
      definition["enchantments"] << { "name" => "place", "forms" => [] }
      napper.update!(definition: definition)
      expect(live(pup).shift!(:toggle)).to be(true)
      expect(live(pup).current_form(:sleep)).to eq("napping")
    end

    it "starts an enchantment the archetype gained, and plans its timers again, firing nothing" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).shift!(:toggle)
      fired.clear
      definition = napper.definition.deep_dup
      definition["enchantments"] << { "name" => "place", "forms" => [{ "name" => "home" }, { "name" => "gone" }] }
      definition["timers"][0]["at"]["amount"] = 3_600
      napper.update!(definition: definition)
      expect(live(pup).current_form(:place)).to eq("home")
      expect(live(pup).timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 09:00"))
      expect(wakes.pluck(:execute_at)).to eq([Time.zone.parse("2026-12-09 08:55")])
      expect(fired).to be_empty
    end

    it "carries a rename into an instance's own signs, and refuses a change that would strand one" do
      at("08:00")
      pup = instance(napper, "Pup", definition: { signs: [{ name: "dozing", parts: [{ is: "napping" }] }] })
      renamed = Archetypes::Rename.call(napper.definition, kind: :form, from: "napping", to: "asleep")
      napper.edit_instances { |extension|
        Archetypes::Rename.call(extension, kind: :form, from: "napping", to: "asleep")
      }
      napper.update!(definition: renamed)
      live(pup).shift!(:toggle)
      expect(live(pup).holds?(:dozing)).to be(true)

      bare = napper.reload.definition.deep_dup
      bare["enchantments"][0]["forms"].pop
      bare["shifts"] = []
      bare["timers"] = []
      expect(napper.update(definition: bare)).to be(false)
      expect(napper.errors.full_messages).to include(a_string_including("Pup:", "asleep"))
    end
  end

  context "with a repeat measured by a trait" do
    let(:bell) {
      define(
        "Bell",
        traits:       [{ name: "gap", type: "duration" }],
        enchantments: [{ name: "power", forms: %w[idle live] }],
        shifts:       [{ name: "start", routes: [{ from: "idle", to: "live" }] }],
        timers:       [{ name: "ring", while: "live", at: { amount: "1m" }, every: "gap" }],
      )
    }

    it "goes off once while the trait is empty or too short" do
      at("08:00")
      ding = instance(bell, "Ding")
      live(ding).shift!(:start)
      at("08:01")
      live(ding).refresh!
      expect(timers_fired).to eq(["ring"])
      live(ding).set_trait!(:gap, "0")
      at("08:02")
      live(ding).refresh!
      expect(timers_fired).to eq(["ring"])
    end

    it "refuses a negative length" do
      ding = instance(bell, "Ding")
      expect { live(ding).set_trait!(:gap, "-5m") }.to raise_error(Enchantments::Error, /negative/)
    end
  end

  context "when a timer another is measured from moves" do
    it "doesn't fire a dependent again when its new time is already past" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).shift!(:toggle)
      at("09:55")
      live(pup).refresh!
      at("09:57")
      live(pup).move_timer!(:wake, -15 * 60)
      expect(timers_fired).to eq(%w[take_cover wake])
    end

    it "refuses to restart the dependent, naming the timer to restart" do
      at("08:00")
      pup = instance(napper, "Pup")
      live(pup).shift!(:toggle)
      expect { live(pup).restart_timer!(:take_cover) }.to raise_error(
        Enchantments::Error, "take_cover is measured from wake; restart wake instead"
      )
    end
  end

  context "when skipping" do
    let(:chime) {
      define(
        "Chime",
        traits:       [{ name: "meals", type: "schedule", default: "09:00 12:00 17:00" }],
        enchantments: [{ name: "sleep", forms: %w[awake napping] }, { name: "food", forms: %w[fed hungry] }],
        shifts:       [toggle, { name: "eat", routes: [{ from: "hungry", to: "fed" }] }],
        timers:       [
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
      live(kit).shift!(:toggle)
      at("09:00")
      live(kit).refresh!
      expect(timers_fired).not_to include("wake")
    end

    it "passes over the next repeat only" do
      at("08:00")
      kit = instance(chime, "Kit")
      live(kit).shift!(:toggle)
      at("08:05")
      live(kit).refresh!
      live(kit).skip_timer!(:ring)
      expect(live(kit).timer_due(:ring)).to eq(Time.zone.parse("2026-12-09 08:15"))
      at("08:15")
      live(kit).refresh!
      expect(timers_fired.count("ring")).to eq(2)
    end

    it "moves an overdue slot of a schedule on to the next one ahead, which goes off", :aggregate_failures do
      at("07:00")
      kit = instance(chime, "Kit", forms: { food: "hungry" })
      live(kit).shift!(:eat)
      at("09:00")
      live(kit).refresh!
      at("10:00")
      live(kit).skip_timer!(:meal)
      expect(live(kit).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 12:00"))
      expect(kit.reload.data["skip_next"]).to be_empty
      live(kit).skip_timer!(:meal)
      expect(live(kit).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 17:00"))
      at("12:00")
      live(kit).refresh!
      expect(timers_fired.count("meal")).to eq(1)
      at("17:00")
      live(kit).refresh!
      expect(timers_fired.count("meal")).to eq(2)
    end

    it "stops what was ringing for an overdue slot until the next one" do
      definition = chime.definition.deep_dup
      definition["timers"] << { "name" => "nag", "while" => "fed", "at" => { "from" => "meal" }, "every" => "5m" }
      chime.update!(definition: definition)
      at("07:00")
      kit = instance(chime, "Kit", forms: { food: "hungry" })
      live(kit).shift!(:eat)
      at("09:00")
      live(kit).refresh!
      at("09:02")
      live(kit).skip_timer!(:meal)
      at("09:05")
      live(kit).refresh!
      expect(timers_fired.count("nag")).to eq(1)
      at("12:00")
      live(kit).refresh!
      expect(timers_fired.count("nag")).to eq(2)
    end

    it "leaves a one-time timer that already went off for its next run" do
      at("08:00")
      kit = instance(chime, "Kit")
      live(kit).shift!(:toggle)
      at("09:00")
      live(kit).refresh!
      live(kit).skip_timer!(:wake)
      expect(kit.reload.data["skip_next"]).to eq("wake" => 1)
    end
  end

  context "with schedule slots" do
    let(:hen) {
      define(
        "Hen",
        traits:       [{ name: "meals", type: "schedule", default: "19:00" }],
        enchantments: [{ name: "food", forms: %w[fed hungry] }],
        shifts:       [{ name: "eat", routes: [{ from: "hungry", to: "fed" }] }],
        timers:       [{ name: "meal", while: "fed", at: { from: "meals", gap: "1h" } }],
      )
    }

    it "never fires a slot already behind it when the schedule changes" do
      at("07:00")
      clucky = instance(hen, "Clucky", forms: { food: "hungry" })
      live(clucky).shift!(:eat)
      at("12:00")
      live(clucky).set_trait!(:meals, "09:00 19:00")
      expect(timers_fired).to be_empty
      expect(live(clucky).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 19:00"))
    end

    it "comes up long after it was fed on the next slot from now" do
      at("08:00")
      clucky = instance(hen, "Clucky", forms: { food: "fed" }, since: { food: "2026-11-20 07:00" })
      expect(live(clucky).timer_due(:meal)).to eq(Time.zone.parse("2026-12-09 19:00"))
      at("08:01")
      live(clucky).refresh!
      expect(timers_fired).to be_empty
    end

    it "refuses a time of day that doesn't exist" do
      clucky = instance(hen, "Clucky", forms: { food: "hungry" })
      expect { live(clucky).set_trait!(:meals, "25:00") }.to raise_error(Enchantments::Error, /25:00/)
      expect { live(clucky).set_trait!(:meals, "noon") }.to raise_error(Enchantments::Error, /noon/)
    end
  end

  context "with a timer held back until a sign holds" do
    let(:sitter) {
      define(
        "Sitter",
        traits:       [{ name: "nap_times", type: "schedule", default: "12:00" }],
        enchantments: [{ name: "sleep", forms: %w[awake napping] }, { name: "place", forms: %w[home gone] }],
        shifts:       [
          { name: "leave", routes: [{ from: "home", to: "gone" }] },
          { name: "come_home", routes: [{ from: "gone", to: "home" }] },
        ],
        signs:        [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ sign: "around", held: "2m" }] },
        ],
        timers:       [{ name: "nap_due", while: "awake", at: { from: "nap_times" }, only_when: "settled" }],
      )
    }

    it "gives the moment it will go off once only time stands in the way" do
      at("10:00")
      pup = instance(sitter, "Pup")
      live(pup).shift!(:leave)
      at("12:30")
      live(pup).refresh!
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 12:00"))
      at("13:00")
      live(pup).shift!(:come_home)
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 13:02"))
      expect(live(pup).view[:timers].first).to include(waiting: true, due: "2026-12-09T20:02:00.000Z")
      expect(wakes.pluck(:name, :execute_at)).to eq([["Pup: Nap Due", Time.zone.parse("2026-12-09 13:02")]])
      expect(timers_fired).to be_empty
      at("13:02")
      live(pup).refresh!
      expect(timers_fired).to eq(["nap_due"])
    end

    it "skips past every slot already behind it to the first one still ahead" do
      definition = sitter.definition.deep_dup
      definition["traits"].first["default"] = "12:00 17:00 22:00"
      sitter.update!(definition: definition)
      at("10:00")
      pup = instance(sitter, "Pup")
      live(pup).shift!(:leave)
      at("19:48")
      live(pup).refresh!
      live(pup).skip_timer!(:nap_due)
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 22:00"))
    end

    it "forgets the moment when what it waited on stops" do
      at("10:00")
      pup = instance(sitter, "Pup")
      live(pup).shift!(:leave)
      at("13:00")
      live(pup).shift!(:come_home)
      at("13:01")
      live(pup).shift!(:leave)
      expect(live(pup).timer_due(:nap_due)).to eq(Time.zone.parse("2026-12-09 12:00"))
    end
  end

  context "when a timer or shift is switched off" do
    def switch(archetype, kind, name, disabled)
      definition = archetype.reload.definition.deep_dup
      definition[kind].find { |item| item["name"] == name }["disabled"] = disabled
      archetype.update!(definition: definition)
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
      live(pup).shift!(:toggle)
      expect(wakes.pluck(:name)).to eq(["Pup: Take Cover"])
      switch(napper, "timers", "wake", true)
      expect(live(pup).timer_due(:wake)).to be_nil
      expect(live(pup).timer_due(:take_cover)).to be_nil
      expect(wakes).to be_empty
      at("10:30")
      live(pup).refresh!
      expect(timers_fired).to be_empty
    end

    it "starts the timer again from the form's start once switched back on" do
      at("08:00")
      pup = instance(napper, "Pup")
      switch(napper, "timers", "wake", true)
      live(pup).shift!(:toggle)
      at("09:00")
      switch(napper, "timers", "wake", false)
      expect(live(pup).timer_due(:wake)).to eq(Time.zone.parse("2026-12-09 10:00"))
    end

    it "sends nothing when the shift is off, and can't be sent from the page" do
      at("08:00")
      pup = instance(napper, "Pup")
      switch(napper, "shifts", "toggle", true)
      expect(live(pup).shift!(:toggle)).to be(false)
      expect(live(pup).current_form(:sleep)).to eq("awake")
      expect(live(pup).view[:shifts]).to eq([{ name: "toggle", ready: false, disabled: true }])
      switch(napper, "shifts", "toggle", false)
      expect(live(pup).shift!(:toggle)).to be(true)
    end
  end

  context "with a timer at each time on a schedule" do
    let(:patient) {
      define(
        "Patient",
        traits:       [{ name: "check_ins", type: "schedule", default: "09:00 21:00" }],
        enchantments: [{ name: "health", forms: %w[well sick] }],
        shifts:       [
          { name: "fall_ill", routes: [{ from: "well", to: "sick" }] },
          { name: "recover", routes: [{ from: "sick", to: "well" }] },
        ],
        timers:       [
          { name: "check_in", while: "sick", at: { from: "check_ins" }, each_slot: true },
          { name: "heads_up", while: "sick", at: { from: "check_ins", sign: "-", amount: "15m" }, each_slot: true },
        ],
      )
    }

    def on(day, clock)
      travel_to(Time.zone.parse("#{day} #{clock}"))
    end

    def sick_patient
      @sick_patient ||= instance(patient, "Bo").tap { |bo| live(bo).shift!(:fall_ill) }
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
      live(sick_patient).shift!(:recover)
      expect(live(sick_patient).timer_due(:check_in)).to be_nil
      on("2026-12-09", "21:00")
      live(sick_patient).refresh!
      expect(timers_fired.count("check_in")).to eq(1)
    end

    it "is refused on a timer that isn't measured from a schedule, or that also repeats" do
      definition = Enchantments::Definition.normalize(
        {
          traits:       [{ name: "check_ins", type: "schedule", default: "09:00" }],
          enchantments: [{ name: "health", forms: %w[well sick] }],
          timers:       [
            { name: "nag", while: "sick", at: { amount: "1h" }, each_slot: true },
            { name: "pester", while: "sick", at: { from: "check_ins" }, each_slot: "1", every: "1h" },
          ],
        },
        kind: :standard,
      )
      expect(definition["timers"].pluck("each_slot")).to eq([true, true])
      expect(Enchantments::Definition.new(definition).errors).to include(
        a_string_including("Timer `nag` goes off at each time"),
        a_string_including("Timer `pester` can't both repeat"),
      )
    end
  end

  context "when changed is sent" do
    it "stops an attunement that changes its own instance at the depth limit" do
      at("08:00")
      pup = instance(napper, "Pup")
      rounds = 0
      allow(::Arcana).to(receive(:invoke).and_wrap_original { |original, *args, **kwargs|
        if args[2].is_a?(Hash) && args[2]["changed"]
          rounds += 1
          raise "never stopped" if rounds > 40

          live(pup).shift!(:toggle)
        end
        original.call(*args, **kwargs)
      })
      allow(::Arcana::Errors).to receive(:report)
      live(pup).shift!(:toggle)
      expect(rounds).to be <= described_class::MAX_DEPTH
      expect(::Arcana::Errors).to have_received(:report).with(an_instance_of(Enchantments::Error))
    end

    it "isn't sent when only the wake-up moved" do
      archetype = define(
        "Watcher",
        enchantments: [{ name: "sleep", forms: %w[awake napping] }, { name: "volume", forms: %w[normal quiet] }],
        signs:        [{ name: "settled", parts: [{ is: "awake", held: "2m" }, { is: "normal" }] }],
      )
      at("08:00")
      cat = instance(archetype, "Cat", forms: { volume: "quiet" })
      fired.clear
      at("08:02")
      live(cat).refresh!
      expect(fired).to be_empty
    end
  end
end
