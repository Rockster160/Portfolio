// Drives hearth_enchantments.js the way a hearth tablet would - a copy from
// the server, presses, Home Assistant changes, the clock moving, the server
// going away - and prints what it did, as JSON for hearth_enchantments_spec.rb.
// The server, storage, clock and every effect are stubs that record.
import { initHearthEnchantments } from "../../app/javascript/src/pages/familiar/hearth_enchantments.js";

const MINUTE = 60 * 1000;
let clock = Date.parse("2026-12-09T17:00:00.000Z");
const timers = [];
const played = [];

function memoryStorage() {
  const map = new Map();
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => map.set(key, String(value)),
    removeItem: (key) => map.delete(key),
  };
}

const definition = {
  traits: [
    { name: "quiet_until", type: "date", default: null },
    { name: "quiet_length", type: "duration", default: 600 },
  ],
  enchantments: [
    { name: "sleep", forms: [{ name: "awake", start: true }, { name: "napping" }] },
    { name: "volume", forms: [{ name: "normal", start: true }, { name: "quiet" }] },
  ],
  shifts: [
    { name: "nap", routes: [{ enchantment: "sleep", from: "awake", to: "napping" }] },
    { name: "wake_up", routes: [{ enchantment: "sleep", from: "napping", to: "awake" }] },
    {
      name: "nap_toggle",
      routes: [
        { enchantment: "sleep", from: "awake", to: "napping" },
        { enchantment: "sleep", from: "napping", to: "awake" },
      ],
    },
    { name: "quiet", routes: [{ enchantment: "volume", from: "normal", to: "quiet" }] },
    { name: "unquiet", routes: [{ enchantment: "volume", from: "quiet", to: "normal" }] },
  ],
  signs: [{ name: "asleep", mode: "all", parts: [{ is: "napping" }] }],
  timers: [
    {
      name: "quiet_ends",
      while: "quiet",
      send: "unquiet",
      at: { from: "quiet_until", sign: "+", fallback: { sign: "+", amount: "quiet_length" } },
    },
  ],
  local: {
    hearth_tags: ["Pets"],
    presses: [
      {
        button: "Pup Nap Toggle",
        choose: [{ when: "asleep", shift: "wake_up", log: "Up" }, { shift: "nap", log: "Nap" }],
      },
      { button: "Pup Quiet", choose: [{ shift: "quiet", traits: { quiet_until: "+quiet_length" } }] },
    ],
    triggers: [{ entity: "binary_sensor.pup_door", to: "on", shift: "nap_toggle" }],
    effects: [
      { on: "napping", face: "sleeping" },
      { timer: "quiet_ends", offline: true, say: "Quiet's over" },
      { off: "quiet", hass: { domain: "light", service: "turn_on", data: { entity_id: "light.lamp" } } },
    ],
  },
};

const at = (ms) => new Date(ms).toISOString();
const serverData = (sleep = "awake") => ({
  forms: {
    sleep: { form: sleep, since: at(clock - 60 * MINUTE), entry: "s1" },
    volume: { form: "normal", since: at(clock - 60 * MINUTE), entry: "v1" },
  },
  signs: { asleep: { holds: sleep === "napping", since: at(clock - 60 * MINUTE) } },
  traits: {},
  timers: {},
  cooldowns: {},
  skip_next: {},
  wake: {},
});
const bundle = (sleep) => ({
  timezone: "America/Denver",
  buttons: { 5: "Pup Nap Toggle", 6: "Pup Quiet", 7: "Something Else" },
  instances: [{
    name: "Pup",
    carried: true,
    definition,
    order: { signs: ["asleep"], timers: ["quiet_ends"] },
    data: serverData(sleep),
    created_at: at(clock - 120 * MINUTE),
  }],
});

let serverUp = true;
let serverSleep = "awake";
const fetchImpl = async () => {
  if (!serverUp) throw new TypeError("Failed to fetch");
  return { ok: true, json: async () => bundle(serverSleep) };
};

let waiting = [];
const storage = memoryStorage();
const options = {
  hearthId: "54",
  storage,
  fetchImpl,
  now: () => clock,
  setTimer: (fn, ms) => timers.push({ fn, at: clock + ms }) - 1,
  clearTimer: (id) => (timers[id] = null),
  pending: () => waiting,
  monitor: null,
  play: {
    face: (faces) => played.push(["face", faces[0]]),
    say: (text) => played.push(["say", text]),
    sound: () => played.push(["sound"]),
    ring: () => played.push(["ring"]),
    hass: (domain, service, data) => played.push(["hass", domain, service, data.entity_id]),
  },
};

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const form = (hearth, name) => hearth.engine().form("Pup", name);
// Moves the clock and runs whatever was due by then.
function advance(ms) {
  clock += ms;
  timers.forEach((timer, index) => {
    if (timer && timer.at <= clock) {
      timers[index] = null;
      timer.fn();
    }
  });
}

const out = {};
const hearth = initHearthEnchantments(options);
await flush();

// A press: acted on here at once, and the request that goes to the server.
const first = hearth.press(5);
out.press = { requests: first, sleep: form(hearth, "sleep"), played: played.splice(0) };
out.unknown_button = hearth.press(7);

// The server's copy arrives before the press landed: the press stays on top.
waiting = [{ requests: first }];
await hearth.refresh();
out.pending_kept = form(hearth, "sleep");
// Once it has landed, the server's copy is the truth, even when it says
// something else happened since.
waiting = [];
await hearth.refresh();
out.after_landed = form(hearth, "sleep");
played.splice(0);

// Home Assistant: one change each, however many times it arrives.
hearth.onHassState({ entity_id: "binary_sensor.pup_door", state: "on", context_id: "c1", at: at(clock) });
const afterFirst = form(hearth, "sleep");
hearth.onHassState({ entity_id: "binary_sensor.pup_door", state: "on", context_id: "c1", at: at(clock) });
const afterRepeat = form(hearth, "sleep");
hearth.onHassState({ entity_id: "binary_sensor.pup_door", state: "off", context_id: "c2", at: at(clock) });
const afterOff = form(hearth, "sleep");
hearth.onHassState({ entity_id: "binary_sensor.pup_door", state: "on", context_id: "c3", at: at(clock) });
out.hass = { first: afterFirst, repeat: afterRepeat, off: afterOff, next: form(hearth, "sleep") };

// The server goes away: a quiet press counts its own end, and that end
// plays the offline effect and sends the follow-up shift here.
serverUp = false;
await hearth.refresh();
played.splice(0);
const quiet = hearth.press(6);
out.quiet = { volume: form(hearth, "volume"), body: quiet[0].body };
advance(9 * MINUTE);
out.quiet.before_end = form(hearth, "volume");
advance(1 * MINUTE + 1000);
out.quiet.after_end = form(hearth, "volume");
out.quiet.played = played.splice(0);

// A reload with no server: the tablet carries on from what it kept.
hearth.destroy();
const reloaded = initHearthEnchantments({ ...options, pending: () => [] });
await flush();
out.reloaded = { sleep: form(reloaded, "sleep"), press: reloaded.press(5) != null, after: form(reloaded, "sleep") };

// With the server there, an effect marked offline is left to the server.
serverUp = true;
await reloaded.refresh();
played.splice(0);
reloaded.press(6);
advance(10 * MINUTE + 1000);
out.online_quiet = { after_end: form(reloaded, "volume"), played: played.splice(0) };

console.log(JSON.stringify(out));
