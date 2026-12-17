# The tablet's engine (enchantment_engine.js) against the server's
# (Enchantments::Engine): the same instances, the same changes at the same
# moments, and after each one the same forms, signs and timers. The tablet
# starts from the copy Familiar::HearthOffline sends it.
RSpec.describe "enchantment_engine.js" do
  let(:user) { create(:user) }
  let(:steps) {
    [
      { at: "10:01:00", op: :shift, instance: "Whisper", shift: "nap_toggle" },
      { at: "10:01:05", op: :shift, instance: "Whisper", shift: "nap_toggle" },
      { at: "12:01:02", op: :tick },
      { at: "12:06:03", op: :tick },
      { at: "12:07:00", op: :shift, instance: "Whisper", shift: "wake_up" },
      { at: "12:08:00", op: :shift, instance: "Kennel", shift: "close" },
      { at: "12:13:01", op: :tick },
      { at: "12:14:00", op: :apply, instance: "Whisper", shift: "quiet", quiet_for: 20.minutes, back: 30 },
      { at: "12:34:02", op: :tick },
      { at: "12:40:00", op: :shift, instance: "Kennel", shift: "open" },
      { at: "12:55:00", op: :tick },
      { at: "16:30:00", op: :shift, instance: "Whisper", shift: "fed" },
      { at: "19:00:03", op: :tick },
      { at: "19:46:00", op: :tick },
      { at: "20:00:00", op: :apply, instance: "Whisper", shift: "fed", back: 120 },
      { at: "20:10:00", op: :shift, instance: "Whisper", shift: "nap_toggle" },
      { at: "20:12:00", op: :apply, instance: "Whisper", shift: "wake_up", back: 300 },
      { at: "20:13:00", op: :apply, instance: "Whisper", shift: "wake_up", back: 60 },
      { at: "2026-12-10 09:00:02", op: :tick },
      { at: "2026-12-10 09:45:03", op: :tick },
      ]
  }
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
          { name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] },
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
          { name: "settled_ping", while: "settled", at: { amount: "10m" } },
        ],
      },
    )
  }

  let(:kennel_class) {
    user.archetypes.create!(
      name:       "Kennel",
      kind:       :enchantment,
      definition: {
        enchantments: [{ forms: %w[closed open] }],
        shifts:       [
          { name: "open", routes: [{ from: "closed", to: "open" }] },
          { name: "close", routes: [{ from: "open", to: "closed" }] },
        ],
      },
    )
  }

  let(:extension) {
    {
      signs:  [{ name: "kenneled", parts: [{ instance: "Kennel", is: "closed" }, { is: "awake" }] }],
      timers: [{ name: "kennel_alarm", while: "kenneled", at: { amount: "5m" }, every: "5m" }],
      local:  { hearth_tags: ["Pets"] },
    }
  }

  before do
    allow(::Arcana).to(receive(:invoke).and_wrap_original { |original, *args, **kwargs|
      fired << [args[2]["instance"], args[2]["timer"]] if args[1].to_s == "enchantment" && args[2]["timer"]
      original.call(*args, **kwargs)
    })
  end

  around do |example|
    Time.use_zone("America/Denver") { example.run }
  end

  def moment(clock)
    Time.zone.parse(clock.include?("-") ? clock : "2026-12-09 #{clock}")
  end

  def engine_for(name)
    Enchantments::Engine.new(Instance.named(user, name))
  end

  # What has to agree: each enchantment's form and since, each sign's answer,
  # and each timer's next time, whether it waits, and whether it went off.
  def comparable(data)
    {
      "forms"  => data["forms"].transform_values { |record| record.slice("form", "since") },
      "signs"  => data["signs"].transform_values { |record| record["holds"] },
      "timers" => data["timers"].transform_values { |record|
        record.slice("due", "waiting", "fired_at", "ready_at")
      },
    }
  end

  it "moves the same as the server through presses, timers, follow-ups and another instance's form" do
    travel_to(moment("10:00"))
    Enchantments::Engine.create!(user, kennel_class, "Kennel", forms: { form: "open" })
    Enchantments::Engine.create!(user, pet, "Whisper", definition: extension, forms: { food: "fed" })
    hearth = user.conversations.create!(mode: :familiar, name: "Pets", metadata: { hearth: true, chore_tags: ["Pets"] })

    bundle = Familiar::HearthOffline.bundle(hearth).deep_stringify_keys
    expect(bundle["instances"].pluck("name")).to contain_exactly("Whisper", "Kennel")
    expect(bundle["instances"].find { |item| item["name"] == "Whisper" }.dig("definition", "local"))
      .to include("hearth_tags" => ["Pets"])

    server = []
    js_steps = steps.map { |step|
      travel_to(moment(step[:at]))
      fired.clear
      js_step = { at: Time.current.utc.iso8601(3), op: step[:op], instance: step[:instance], shift: step[:shift] }
      case step[:op]
      when :shift
        engine_for(step[:instance]).shift!(step[:shift])
      when :tick
        %w[Whisper Kennel].each { |name| engine_for(name).refresh! }
      when :apply
        at = Time.current - step[:back].seconds
        traits = step[:quiet_for] ? { "quiet_until" => at + step[:quiet_for] } : {}
        engine_for(step[:instance]).apply_at!(at, shift: step[:shift], traits: traits)
        js_step[:applied_at] = at.utc.iso8601(3)
        js_step[:traits] = traits.transform_values { |time| time.utc.iso8601(3) }
      end
      server << {
        "data"  => %w[Whisper Kennel].index_with { |name| comparable(Instance.named(user, name).data) },
        "fired" => fired.map { |instance, timer| "#{instance}:#{timer}" }.sort,
      }
      js_step
    }

    script = <<~JS
      import { createEnchantmentEngine } from "#{Rails.root.join("app/javascript/src/pages/familiar/enchantment_engine.js")}";
      const bundle = #{bundle.to_json};
      const steps = #{js_steps.to_json};
      const engine = createEnchantmentEngine({ instances: bundle.instances, zone: bundle.timezone });
      const comparable = (data) => ({
        forms: Object.fromEntries(Object.entries(data.forms).map(([k, r]) => [k, { form: r.form, since: r.since }])),
        signs: Object.fromEntries(Object.entries(data.signs).map(([k, r]) => [k, r.holds])),
        timers: Object.fromEntries(Object.entries(data.timers).map(([k, r]) => [k, Object.fromEntries(
          ["due", "waiting", "fired_at", "ready_at"].filter((f) => r[f] != null).map((f) => [f, r[f]]))])),
      });
      const out = steps.map((step) => {
        const now = Date.parse(step.at);
        let result;
        if (step.op === "shift") result = engine.apply(step.instance, { shift: step.shift, at: now, now });
        if (step.op === "tick") result = engine.tick(now);
        if (step.op === "apply") {
          const traits = Object.fromEntries(Object.entries(step.traits || {}).map(([k, v]) => [k, Date.parse(v)]));
          result = engine.apply(step.instance, { shift: step.shift, traits, at: Date.parse(step.applied_at), now });
        }
        return {
          data: { Whisper: comparable(engine.data("Whisper")), Kennel: comparable(engine.data("Kennel")) },
          fired: result.fires.map((f) => `${f.instance}:${f.timer}`).sort(),
        };
      });
      console.log(JSON.stringify(out));
    JS
    tablet = JsRunner.eval_module(script)

    steps.each_with_index { |step, index|
      expect([step, tablet[index]]).to eq([step, server[index]])
    }
    expect(server.flat_map { |step| step["fired"] }).to include(
      "Whisper:wake",
      "Whisper:wake_ring",
      "Whisper:kennel_alarm",
      "Whisper:quiet_ends",
      "Whisper:get_hungry_at",
      "Whisper:hungry_alarm",
    )
  end
end
