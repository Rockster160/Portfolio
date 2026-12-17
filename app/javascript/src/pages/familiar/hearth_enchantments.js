// A hearth's enchantments, run on the tablet: a press on one of its spell
// buttons, or a Home Assistant button or sensor on the home network, changes
// the pet here at once, with or without the server. The server's copy is laid
// back over this one whenever it arrives, and each press is sent there through
// the hearth's queue, which keeps it until it lands.
//
// What an instance does here is all in its definition's `local` block
// (Familiar::HearthOffline on the server): which spell buttons it answers and
// what each press does, the Home Assistant events that move it, and the
// effects the tablet plays when a form, sign or timer comes up. This file only
// reads that block; nothing is written for one pet in particular.
//
// An effect marked `offline` plays only while the server can't be reached,
// for the ones the server's own spells already play when it can.
import { createEnchantmentEngine } from "./enchantment_engine";
import { durableStorage, hassCall, hassWatch, onApp } from "../../support/hearth_app";

// The sound and alarm modules are loaded on first use, which keeps this one
// free of the page's drawing code wherever it's loaded without a page.
const playSound = (notes) => import("./sound").then((m) => m.playHearthSound(notes));
const ringAlarm = () => import("./alarm").then((m) => m.startAlarm({ hero: null }));

const SEEN_LIMIT = 200;
const MAX_WAIT_MS = 2147483647;

export const PRESS_URL = (hearthId) => `/familiar/hearth/${hearthId}/enchantments/presses`;
const BUNDLE_URL = (hearthId) => `/familiar/hearth/${hearthId}/enchantments`;

function newKey() {
  if (globalThis.crypto?.randomUUID) return `e-${globalThis.crypto.randomUUID()}`;
  return `e-${Date.now()}-${Math.random().toString(36).slice(2, 12)}`;
}

// `pending()` lists the hearth queue's entries still waiting to be sent, so a
// press made here and not yet landed is laid back over a newer server copy
// rather than lost from the screen until it lands.
export function initHearthEnchantments({
  hearthId,
  flashFace,
  sayText,
  pending = () => [],
  storage = durableStorage(),
  fetchImpl = (...args) => globalThis.fetch(...args),
  now = () => Date.now(),
  setTimer = (fn, ms) => setTimeout(fn, ms),
  clearTimer = (id) => clearTimeout(id),
  monitor = globalThis.Monitor,
  play = { face: flashFace, say: sayText, sound: playSound, ring: ringAlarm, hass: hassCall },
} = {}) {
  if (hearthId == null || hearthId === "") return null;

  const KEY = `familiar.hearth.enchantments.${hearthId}`;
  let state = load() || { timezone: "UTC", buttons: {}, instances: [], seen: [], steps: [] };
  let engine = null;
  let wakeTimer = null;
  let reachable = globalThis.navigator?.onLine !== false;
  const lastTrigger = new Map();

  build();

  // ---- keeping the copy ----

  function load() {
    try {
      const raw = JSON.parse(storage?.getItem(KEY) || "null");
      return raw && Array.isArray(raw.instances) ? raw : null;
    } catch (_) {
      return null;
    }
  }

  function save() {
    const data = Object.fromEntries((engine?.snapshot() || []).map((item) => [item.name, item.data]));
    state.instances = state.instances.map((raw) => (data[raw.name] ? { ...raw, data: data[raw.name] } : raw));
    try {
      storage?.setItem(KEY, JSON.stringify(state));
    } catch (_) {}
  }

  function build() {
    engine = createEnchantmentEngine({ instances: state.instances, zone: state.timezone || "UTC" });
    watchHass();
  }

  function carried() {
    return state.instances.filter((raw) => raw.carried);
  }

  function localOf(name) {
    const raw = state.instances.find((item) => item.name.toLowerCase() === String(name).toLowerCase());
    return raw?.definition?.local || {};
  }

  // ---- the server's copy ----

  // Lays the server's copy over this one, then each press made here that
  // hasn't landed yet back on top of it.
  function adopt(bundle) {
    const before = Object.fromEntries((engine?.snapshot() || []).map((item) => [item.name, item.data]));
    state = {
      ...state,
      timezone: bundle.timezone || state.timezone,
      buttons: bundle.buttons || {},
      instances: bundle.instances || [],
    };
    const waiting = waitingKeys();
    state.steps = (state.steps || []).filter((step) => waiting.has(step.key));
    build();
    state.steps.forEach((step) => engine.apply(step.instance, { shift: step.shift, traits: step.traits, at: step.at, now: now() }));
    playChanges(before);
    settle();
  }

  // One instance, as the server says it is now.
  function adoptOne(raw) {
    if (!raw?.name) return;

    const before = Object.fromEntries((engine?.snapshot() || []).map((item) => [item.name, item.data]));
    const index = state.instances.findIndex((item) => item.name === raw.name);
    if (index === -1) state.instances.push(raw);
    else state.instances[index] = raw;
    engine.replace(raw);
    const waiting = waitingKeys();
    state.steps = (state.steps || []).filter((step) => waiting.has(step.key));
    state.steps
      .filter((step) => step.instance === raw.name)
      .forEach((step) => engine.apply(step.instance, { shift: step.shift, traits: step.traits, at: step.at, now: now() }));
    playChanges(before);
    settle();
  }

  function waitingKeys() {
    const keys = new Set();
    (pending() || []).forEach((entry) =>
      (entry.requests || []).forEach((req) => req.body?.client_mutation_id && keys.add(req.body.client_mutation_id)));
    return keys;
  }

  async function refresh() {
    try {
      const response = await fetchImpl(BUNDLE_URL(hearthId), {
        headers: { Accept: "application/json" },
        credentials: "same-origin",
      });
      if (!response.ok) return;

      reachable = true;
      adopt(await response.json());
    } catch (_) {
      reachable = false;
    }
  }

  // ---- acting ----

  function traitValue(instance, name) {
    const data = engine.data(instance);
    if (data?.traits && Object.prototype.hasOwnProperty.call(data.traits, name)) return data.traits[name];
    const raw = state.instances.find((item) => item.name === instance);
    return (raw?.definition?.traits || []).find((trait) => trait.name === name)?.default;
  }

  // "now" is the moment of the change; "+quiet_length" that long after it.
  function resolveTraits(instance, traits, at) {
    const out = {};
    Object.entries(traits || {}).forEach(([name, value]) => {
      if (value === "now") out[name] = at;
      else out[name] = at + (Number.parseInt(traitValue(instance, value.slice(1)), 10) || 0) * 1000;
    });
    return out;
  }

  function act(instance, step, at) {
    const traits = resolveTraits(instance, step.traits, at);
    const result = engine.apply(instance, { shift: step.shift || null, traits, at, now: now() });
    playAll(result);
    settle();
    return { result, traits };
  }

  // A press on a spell button this hearth carries a press for. Answers the
  // requests to queue in place of casting the spell, or null when the button
  // isn't one of them and is cast as it always was.
  function press(buttonId) {
    const button = state.buttons?.[String(buttonId)];
    if (!button) return null;

    for (const raw of carried()) {
      const declared = (localOf(raw.name).presses || []).find((item) =>
        String(item.button).toLowerCase() === String(button).toLowerCase());
      if (!declared) continue;

      const choices = declared.choose || [];
      const index = choices.findIndex((choice) => !choice.when || engine.holds(raw.name, choice.when));
      if (index === -1) return null;

      const at = now();
      const key = newKey();
      const { traits } = act(raw.name, choices[index], at);
      state.steps = [...(state.steps || []), { key, instance: raw.name, shift: choices[index].shift || null, traits, at }];
      save();
      return [{
        url: PRESS_URL(hearthId),
        method: "POST",
        body: { instance: raw.name, button, choice: index, client_mutation_id: key },
      }];
    }
    return null;
  }

  // ---- Home Assistant ----

  function triggers() {
    return carried().flatMap((raw) => (localOf(raw.name).triggers || []).map((trigger, index) => ({
      ...trigger, instance: trigger.instance || raw.name, id: `${raw.name}:${index}`,
    })));
  }

  function watchHass() {
    const list = triggers();
    const entities = [...new Set(list.map((t) => t.entity).filter(Boolean))];
    const events = [...new Set(list.map((t) => t.event).filter(Boolean))];
    if (entities.length || events.length) hassWatch({ entities, events });
  }

  // The same change can reach the tablet twice (a reconnect replays it), and
  // Home Assistant gives each one an id, so each runs once.
  function firstSight(contextId) {
    if (!contextId) return true;

    const seen = state.seen || [];
    if (seen.includes(contextId)) return false;
    state.seen = [...seen, contextId].slice(-SEEN_LIMIT);
    return true;
  }

  function fireTrigger(trigger, detail) {
    const at = Date.parse(detail?.at || "") || now();
    const last = lastTrigger.get(trigger.id);
    if (trigger.debounce && last != null && at - last < trigger.debounce * 1000) return;

    lastTrigger.set(trigger.id, at);
    act(trigger.instance, trigger, Math.min(at, now()));
    save();
  }

  function onHassState(detail) {
    const matching = triggers().filter((t) => t.entity && t.entity === detail?.entity_id &&
      (t.to == null || String(t.to) === String(detail?.state)));
    if (!matching.length || !firstSight(detail?.context_id)) return;

    matching.forEach((trigger) => fireTrigger(trigger, detail));
  }

  function onHassEvent(detail) {
    const matching = triggers().filter((t) => t.event && t.event === detail?.event_type &&
      Object.entries(t.match || {}).every(([key, value]) => String(detail?.data?.[key]) === String(value)));
    if (!matching.length || !firstSight(detail?.context_id)) return;

    matching.forEach((trigger) => fireTrigger(trigger, detail));
  }

  // ---- effects ----

  function effectsFor(instance) {
    return localOf(instance).effects || [];
  }

  function perform(effect) {
    if (effect.offline && reachable) return;

    try {
      if (effect.face) play.face?.([effect.face]);
      if (effect.say) play.say?.(effect.say);
      if (Array.isArray(effect.sound)) play.sound?.(effect.sound);
      if (effect.ring) play.ring?.();
      if (effect.hass) play.hass?.(effect.hass.domain, effect.hass.service, effect.hass.data || {});
    } catch (_) {}
  }

  function playAll({ transitions = [], fires = [] }) {
    transitions.forEach((t) => effectsFor(t.instance).forEach((effect) => {
      if ((t.on && effect.on === t.on) || (t.off && effect.off === t.off)) perform(effect);
    }));
    fires.forEach((f) => effectsFor(f.instance).forEach((effect) => {
      if (effect.timer === f.timer) perform(effect);
    }));
  }

  // A newer server copy moved something: what changed plays here too, judged
  // by the form and the sign's answer, so a copy of a change already made here
  // plays nothing twice.
  function playChanges(before) {
    const transitions = [];
    (engine?.snapshot() || []).forEach(({ name, data }) => {
      const old = before[name];
      if (!old) return;

      Object.entries(data.forms || {}).forEach(([ench, record]) => {
        const was = old.forms?.[ench]?.form;
        if (was === record.form) return;
        if (was) transitions.push({ instance: name, off: was });
        transitions.push({ instance: name, on: record.form });
      });
      Object.entries(data.signs || {}).forEach(([sign, record]) => {
        const was = old.signs?.[sign]?.holds;
        if (was == null || was === record.holds) return;
        transitions.push(record.holds ? { instance: name, on: sign } : { instance: name, off: sign });
      });
    });
    playAll({ transitions });
  }

  // ---- the clock ----

  // Wakes at the next moment anything is due, the way the server's vow does,
  // and looks again then. Nothing runs between.
  function settle() {
    save();
    if (wakeTimer != null) clearTimer(wakeTimer);
    wakeTimer = null;
    const next = engine.nextWake();
    if (next == null) return;

    wakeTimer = setTimer(wake, Math.min(Math.max(next - now(), 0), MAX_WAIT_MS));
  }

  function wake() {
    wakeTimer = null;
    playAll(engine.tick(now()));
    settle();
  }

  // ---- wiring ----

  const unsubscribe = [
    onApp("hass-state", (detail) => onHassState(detail)),
    onApp("hass-event", (detail) => onHassEvent(detail)),
    onApp("hass-connection", (detail) => detail?.connected !== false && watchHass()),
    onApp("resume", () => {
      wake();
      refresh();
    }),
  ];
  const onOnline = () => refresh();
  const onOffline = () => (reachable = false);
  globalThis.addEventListener?.("online", onOnline);
  globalThis.addEventListener?.("offline", onOffline);

  monitor?.subscribe?.("enchantments", {
    connected: () => refresh(),
    received: (payload) => {
      reachable = true;
      adoptOne(payload?.data?.instance);
    },
  });

  wake();
  refresh();

  return {
    press,
    refresh,
    onHassState,
    onHassEvent,
    engine: () => engine,
    reachable: () => reachable,
    destroy() {
      unsubscribe.forEach((off) => off?.());
      globalThis.removeEventListener?.("online", onOnline);
      globalThis.removeEventListener?.("offline", onOffline);
      if (wakeTimer != null) clearTimer(wakeTimer);
    },
  };
}
