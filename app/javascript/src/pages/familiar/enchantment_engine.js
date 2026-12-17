// The enchantment engine (app/service/enchantments/engine.rb and clock.rb),
// run on a hearth tablet over the copy the server sends it, so a pet's forms,
// signs and timers keep moving while the server can't be reached.
//
// It works on the same `data` the server keeps for each instance, in the same
// shape, so the server's copy can replace it whenever one arrives. What it
// leaves to the server: skips, restarts and moved timers (it honours ones the
// server made, never makes its own), the wake-up vow, and the Arcana each
// change sets off. Signs and timers are visited in the order the server worked
// out (`order`), so neither has to be sorted here.
//
// Times inside `data` are ISO strings, as the server writes them; everything in
// between is epoch milliseconds. Pure: no DOM, no storage, no clock of its own.

const EARLY_MS = 5000;
const MIN_EVERY_S = 60;
const SKIP_LIMIT = 100;
const MAX_DEPTH = 15;

const iso = (ms) => (ms == null || Number.isNaN(ms) ? null : new Date(ms).toISOString());

function parse(value) {
  if (value == null || value === "") return null;
  if (typeof value === "number") return value;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? null : ms;
}

function blankData() {
  return { forms: {}, signs: {}, traits: {}, timers: {}, cooldowns: {}, skip_next: {}, wake: {} };
}

function clone(value) {
  return value == null ? value : JSON.parse(JSON.stringify(value));
}

function randomEntry() {
  return Math.floor(Math.random() * 0x100000000).toString(16).padStart(8, "0");
}

// ---- time zones ------------------------------------------------------------
//
// A schedule's "12:00" is noon where the person lives, not where the tablet
// thinks it is, so slots are found in the user's zone.

const partsCache = new Map();

function zoneParts(ms, zone) {
  let format = partsCache.get(zone);
  if (!format) {
    format = new Intl.DateTimeFormat("en-US", {
      timeZone: zone,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    });
    partsCache.set(zone, format);
  }
  const out = {};
  format.formatToParts(new Date(ms)).forEach((part) => {
    if (part.type !== "literal") out[part.type] = Number(part.value);
  });
  return out;
}

function zoneOffsetMs(ms, zone) {
  const p = zoneParts(ms, zone);
  const asUtc = Date.UTC(p.year, p.month - 1, p.day, p.hour % 24, p.minute, p.second);
  return asUtc - (ms - (ms % 1000));
}

// The calendar date `ms` falls on in `zone`, as [year, month, day].
export function zoneDate(ms, zone) {
  const p = zoneParts(ms, zone);
  return [p.year, p.month, p.day];
}

// `hh:mm` on that date in `zone`, as epoch ms.
export function zoneTime([year, month, day], time, zone) {
  const [hours, minutes] = String(time).split(":").map(Number);
  const wall = Date.UTC(year, month - 1, day, hours, minutes || 0);
  let guess = wall - zoneOffsetMs(wall, zone);
  guess = wall - zoneOffsetMs(guess, zone);
  return guess;
}

function nextDay([year, month, day]) {
  const next = new Date(Date.UTC(year, month - 1, day + 1));
  return [next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate()];
}

// ---- one instance's definition ---------------------------------------------

function specOf(definition) {
  const def = definition || {};
  const enchantments = def.enchantments || [];
  const formOwner = {};
  enchantments.forEach((ench) => (ench.forms || []).forEach((form) => (formOwner[form.name] = ench.name)));
  const by = (list) => Object.fromEntries((list || []).map((item) => [item.name, item]));
  return {
    def,
    enchantments,
    shifts: by(def.shifts),
    signs: by(def.signs),
    timers: by(def.timers),
    traits: by(def.traits),
    formOwner,
    isForm: (name) => Object.prototype.hasOwnProperty.call(formOwner, name),
  };
}

// ---- the engine ------------------------------------------------------------

// `instances`: [{ name, definition, data, order: { signs, timers }, created_at }]
// as the server's bundle has them. `zone` is the person's time zone.
export function createEnchantmentEngine({ instances = [], zone = "UTC" } = {}) {
  const byName = new Map();
  instances.forEach((raw) => add(raw));

  function add(raw) {
    const definition = raw.definition || {};
    byName.set(String(raw.name).toLowerCase(), {
      name: raw.name,
      spec: specOf(definition),
      order: raw.order || {
        signs: (definition.signs || []).map((s) => s.name),
        timers: (definition.timers || []).map((t) => t.name),
      },
      createdAt: parse(raw.created_at),
      data: Object.assign(blankData(), clone(raw.data) || {}),
    });
  }

  const get = (name) => byName.get(String(name || "").toLowerCase()) || null;

  // Every change runs in one of these: the change itself, then the signs and
  // timers worked out again, then whatever reads this instance, then any shift
  // a timer sends. Returns what came out of it for the caller to act on.
  function change(object, now, body, out = { transitions: [], fires: [] }, depth = 0) {
    if (depth >= MAX_DEPTH) return { result: null, out };

    const ctx = {
      object,
      spec: object.spec,
      data: object.data,
      now,
      heldMoments: [],
      fires: [],
      followups: [],
    };
    const before = clone(ctx.data);
    const result = body(ctx);
    recomputeSigns(ctx);
    syncTimers(ctx);
    collectTransitions(ctx, before, out);
    ctx.fires.forEach(([timer, due]) => out.fires.push({ instance: object.name, timer, due: iso(due) }));
    ctx.data.wake = { at: iso(nextWake(ctx)) };

    const moved = JSON.stringify(before.forms) !== JSON.stringify(ctx.data.forms) ||
      JSON.stringify(signAnswers(before)) !== JSON.stringify(signAnswers(ctx.data));
    if (moved) {
      readersOf(object).forEach((reader) => change(reader, now, () => null, out, depth + 1));
    }
    ctx.followups.forEach((shiftName) => {
      change(object, now, (inner) => runShift(inner, shiftName, now), out, depth + 1);
    });
    return { result, out };
  }

  function readersOf(object) {
    const lower = object.name.toLowerCase();
    return Array.from(byName.values()).filter((other) =>
      other !== object &&
      Object.values(other.spec.signs).some((sign) =>
        (sign.parts || []).some((part) => String(part.instance || "").toLowerCase() === lower)));
  }

  // ---- forms and shifts ----

  function setForm(ctx, enchantmentName, to, shiftName, at) {
    const current = ctx.data.forms[enchantmentName];
    const record = { form: to, since: iso(at), entry: randomEntry() };
    if (current?.form != null) record.from = current.form;
    if (shiftName != null) record.shift = shiftName;
    ctx.data.forms[enchantmentName] = record;
  }

  function cooling(ctx, shift, at) {
    const last = parse(ctx.data.cooldowns[shift.name]);
    return shift.cooldown != null && last != null && last + shift.cooldown * 1000 > at;
  }

  function applyRoutes(ctx, shift, at) {
    let moved = false;
    const groups = {};
    (shift.routes || []).forEach((route) => (groups[route.enchantment] ||= []).push(route));
    Object.entries(groups).forEach(([enchantmentName, routes]) => {
      const current = ctx.data.forms[enchantmentName]?.form;
      const route = routes.find((r) => r.from === current) || routes.find((r) => r.from === "*");
      if (!route) return;

      setForm(ctx, enchantmentName, route.to, shift.name, at);
      moved = true;
    });
    return moved;
  }

  function runShift(ctx, shiftName, at) {
    const shift = ctx.spec.shifts[shiftName];
    if (!shift || shift.disabled || cooling(ctx, shift, at)) return false;

    const moved = applyRoutes(ctx, shift, at);
    if (moved && shift.cooldown) ctx.data.cooldowns[shift.name] = iso(at);
    return moved;
  }

  function writeTrait(ctx, name, value) {
    const trait = ctx.spec.traits[name];
    if (!trait) return;
    ctx.data.traits[name] = trait.type === "date" && typeof value === "number" ? iso(value) : value;
  }

  function effectiveTraits(ctx) {
    const out = {};
    Object.values(ctx.spec.traits).forEach((trait) => {
      out[trait.name] = Object.prototype.hasOwnProperty.call(ctx.data.traits, trait.name)
        ? ctx.data.traits[trait.name]
        : trait.default;
    });
    return out;
  }

  // ---- signs ----

  function recomputeSigns(ctx) {
    (ctx.object.order.signs || []).forEach((name) => {
      const sign = ctx.spec.signs[name];
      if (!sign) return;

      const holds = signHolds(ctx, sign);
      const record = ctx.data.signs[name];
      if (record && record.holds === holds) return;

      ctx.data.signs[name] = { holds, since: iso(ctx.now) };
    });
    Object.keys(ctx.data.signs).forEach((name) => {
      if (!ctx.spec.signs[name]) delete ctx.data.signs[name];
    });
  }

  function signHolds(ctx, sign) {
    const results = (sign.parts || []).map((part) => partTrue(ctx, part, sign.name));
    return sign.mode === "any" ? results.some(Boolean) : results.every(Boolean);
  }

  function partTrue(ctx, part, signName) {
    let [holds, since] = partHolds(ctx, part);
    holds = holds && held(ctx, since, part.held, signName);
    return part.not ? !holds : holds;
  }

  function partHolds(ctx, part) {
    if (part.instance) {
      const other = get(part.instance);
      if (!other) return [false, null];

      const record = part.is
        ? other.data.forms[other.spec.formOwner[part.is]]
        : other.data.signs[part.sign];
      const holds = part.is ? record?.form === part.is : record?.holds === true;
      return [holds, record?.since ?? null];
    }
    if (part.is) {
      const record = ctx.data.forms[ctx.spec.formOwner[part.is]];
      return [record?.form === part.is, record?.since ?? null];
    }
    const record = ctx.data.signs[part.sign];
    return [record?.holds === true, record?.since ?? null];
  }

  function held(ctx, since, heldFor, signName) {
    if (heldFor == null) return true;

    const started = parse(since);
    if (started == null) return false;

    const moment = started + heldFor * 1000;
    if (moment <= ctx.now + EARLY_MS) return true;

    ctx.heldMoments.push([moment, signName]);
    return false;
  }

  function signAnswers(data) {
    return Object.fromEntries(Object.entries(data.signs || {}).map(([name, record]) => [name, record.holds]));
  }

  function holdsNow(ctx, name) {
    if (!name) return true;
    if (ctx.spec.isForm(name)) return ctx.data.forms[ctx.spec.formOwner[name]]?.form === name;
    return ctx.data.signs[name]?.holds === true;
  }

  function readyAt(ctx, name) {
    const sign = ctx.spec.signs[name];
    if (!sign) return null;

    const moments = (sign.parts || []).map((part) => partReadyAt(ctx, part, sign.name));
    if (sign.mode === "any") {
      const present = moments.filter((m) => m != null);
      return present.length ? Math.min(...present) : null;
    }
    return moments.every((m) => m != null) ? Math.max(...moments) : null;
  }

  function partReadyAt(ctx, part, signName) {
    if (partTrue(ctx, part, signName)) return ctx.now;
    if (part.not || part.held == null) return null;

    const [holds, since] = partHolds(ctx, part);
    const started = parse(since);
    return holds && started != null ? started + part.held * 1000 : null;
  }

  // ---- the clock (clock.rb) ----

  function seconds(ctx, traits, amount) {
    if (amount == null) return null;
    if (typeof amount === "number") return amount;
    const value = Number.parseInt(traits[amount], 10) || 0;
    return value > 0 ? value : null;
  }

  function every(ctx, traits, timer) {
    const amount = seconds(ctx, traits, timer.every);
    return amount != null && amount >= MIN_EVERY_S ? amount : null;
  }

  function offset(time, sign, amount) {
    if (amount == null) return time;
    return sign === "-" ? time - amount * 1000 : time + amount * 1000;
  }

  function nextSlot(times, earliest, skip) {
    const list = [].concat(times || []);
    if (!list.length) return null;

    let date = zoneDate(earliest, zone);
    const slots = [];
    for (let guard = 0; slots.length <= skip && guard < 400; guard += 1) {
      const day = list.map((time) => zoneTime(date, time, zone)).sort((a, b) => a - b);
      slots.push(...day.filter((slot) => slot >= earliest));
      date = nextDay(date);
    }
    return slots[skip] ?? null;
  }

  function slotAfter(ctx, traits, timer, record) {
    const at = timer.at || {};
    let last = parse(record.slot);
    const fired = parse(record.fired_at);
    if (last == null) return null;

    let skip = Number(record.skip) || 0;
    for (let guard = 0; guard < 1000; guard += 1) {
      const slot = nextSlot(traits[at.from], last + 1000, 0);
      if (slot == null) return null;

      const due = offset(slot, at.sign, seconds(ctx, traits, at.amount));
      last = slot;
      if (due < fired - EARLY_MS) continue;
      if (skip === 0) return due;
      skip -= 1;
    }
    return null;
  }

  function scheduled(ctx, timer) {
    return ctx.spec.traits[timer.at?.from]?.type === "schedule";
  }

  function scheduleKey(ctx, traits, timer) {
    const at = timer.at || {};
    const times = [].concat(traits[at.from] ?? []);
    const gap = seconds(ctx, traits, at.gap);
    return `${times.join(" ")}|${gap ?? ""}`;
  }

  function anchor(ctx, traits, timer, record, armedAt) {
    const at = timer.at || {};
    const baseTime = record.restarted_at ? parse(record.restarted_at) : armedAt;
    const from = at.from;
    let base;
    if (from === "entered") {
      base = baseTime;
    } else if (ctx.spec.timers[from]) {
      const other = ctx.data.timers[from];
      base = other ? parse(other.at) : null;
    } else if (scheduled(ctx, timer)) {
      const gap = seconds(ctx, traits, at.gap) || 0;
      const earliest = Math.max(...[baseTime + gap * 1000, parse(record.floor)].filter((m) => m != null));
      base = nextSlot(traits[from], earliest, Number(record.skip) || 0);
    } else {
      const date = parse(traits[from]);
      if ((date == null || date <= baseTime) && at.fallback) {
        return offset(baseTime, at.fallback.sign, seconds(ctx, traits, at.fallback.amount));
      }
      base = date;
    }
    if (base == null) return null;
    return offset(base, at.sign, seconds(ctx, traits, at.amount));
  }

  function due(ctx, traits, timer, record, armedAt) {
    if (record.skipped) return null;

    if (record.fired_at) {
      const last = parse(record.fired_at);
      const override = parse(record.override);
      if (override != null && override > last) return override;
      if (timer.each_slot) return slotAfter(ctx, traits, timer, record);

      const repeat = every(ctx, traits, timer);
      return repeat ? last + repeat * 1000 : null;
    }
    if (record.override) return parse(record.override);
    return anchor(ctx, traits, timer, record, armedAt);
  }

  // ---- timers (engine.rb#sync_timers) ----

  function armingOf(ctx, timer) {
    const name = timer.while;
    if (!name) return [ctx.object.createdAt ?? ctx.now, "always"];

    if (ctx.spec.isForm(name)) {
      const record = ctx.data.forms[ctx.spec.formOwner[name]];
      if (record?.form !== name) return [null, null];
      return [parse(record.since), record.entry];
    }
    const record = ctx.data.signs[name];
    if (record?.holds !== true) return [null, null];
    return [parse(record.since), `sign:${record.since}`];
  }

  function anchorOf(ctx, traits, timer) {
    const from = timer.at?.from;
    if (ctx.spec.timers[from]) return ctx.data.timers[from]?.at ?? null;
    if (ctx.spec.traits[from]?.type === "date") return traits[from] ?? null;
    if (scheduled(ctx, timer)) return scheduleKey(ctx, traits, timer);
    return null;
  }

  function syncTimers(ctx) {
    const traits = effectiveTraits(ctx);
    (ctx.object.order.timers || []).forEach((name) => {
      const timer = ctx.spec.timers[name];
      if (!timer) return;

      const [armedAt, arming] = armingOf(ctx, timer);
      if (arming == null || timer.disabled) {
        delete ctx.data.timers[name];
        return;
      }

      let record = ctx.data.timers[name];
      const anchorAt = anchorOf(ctx, traits, timer);
      let quiet = false;
      const anchorMoved = record && (record.anchor_at ?? null) !== anchorAt;
      if (record && record.arming === arming && anchorMoved && scheduled(ctx, timer) && record.fired_at) {
        record.anchor_at = anchorAt;
      } else if (!record || record.arming !== arming || anchorMoved) {
        quiet = !!record && record.arming === arming && !!record.fired_at;
        const kept = record && record.arming === arming && scheduled(ctx, timer) ? record.skip : null;
        record = { arming };
        if (anchorAt != null) record.anchor_at = anchorAt;
        if (scheduled(ctx, timer)) record.floor = iso(ctx.now);
        if (kept) record.skip = (Number(record.skip) || 0) + Number(kept);
      }
      ctx.data.timers[name] = record;
      advance(ctx, traits, timer, record, armedAt, quiet);
    });
    Object.keys(ctx.data.timers).forEach((name) => {
      if (!ctx.spec.timers[name]) delete ctx.data.timers[name];
    });
  }

  function advance(ctx, traits, timer, record, armedAt, quiet) {
    for (let i = 0; i < 10; i += 1) {
      delete record.waiting;
      delete record.ready_at;
      const when = due(ctx, traits, timer, record, armedAt);
      if (!record.fired_at) record.at = iso(when);
      record.due = iso(when);
      Object.keys(record).forEach((key) => record[key] == null && delete record[key]);
      if (when == null || when > ctx.now + EARLY_MS) return;

      if (quiet) {
        quiet = false;
        wentOff(ctx, traits, timer, record, when);
        delete record.override;
        continue;
      }

      if (!holdsNow(ctx, timer.only_when)) {
        record.waiting = true;
        const ready = readyAt(ctx, timer.only_when);
        if (ready != null) record.ready_at = iso(ready);
        return;
      }

      wentOff(ctx, traits, timer, record, when);
      const override = parse(record.override);
      if (override != null && override <= ctx.now) delete record.override;

      ctx.fires.push([timer.name, when]);
      if (timer.send) ctx.followups.push(timer.send);
    }
  }

  function wentOff(ctx, traits, timer, record, when) {
    record.fired_at = iso(ctx.now);
    if (!timer.each_slot) return;

    const at = timer.at || {};
    record.slot = iso(offset(when, at.sign === "-" ? "+" : "-", seconds(ctx, traits, at.amount)));
    delete record.skip;
  }

  function nextWake(ctx) {
    const moments = [];
    Object.values(ctx.data.timers).forEach((record) => {
      const when = parse(record.waiting ? record.ready_at : record.due);
      if (when != null && when > ctx.now) moments.push(when);
    });
    ctx.heldMoments.forEach(([moment]) => moments.push(moment));
    return moments.length ? Math.min(...moments) : null;
  }

  // ---- what changed ----

  function collectTransitions(ctx, before, out) {
    const name = ctx.object.name;
    ctx.spec.enchantments.forEach((ench) => {
      const old = before.forms?.[ench.name];
      const now = ctx.data.forms[ench.name];
      if (!now || old?.entry === now.entry) return;

      if (old) out.transitions.push({ instance: name, enchantment: ench.name, off: old.form, to: now.form });
      out.transitions.push({ instance: name, enchantment: ench.name, on: now.form, from: old?.form ?? null });
    });
    Object.keys(ctx.spec.signs).forEach((sign) => {
      const old = before.signs?.[sign]?.holds;
      const now = ctx.data.signs[sign]?.holds;
      if (old == null || old === now) return;

      out.transitions.push(now ? { instance: name, sign, on: sign } : { instance: name, sign, off: sign });
    });
  }

  // ---- the public face ----

  return {
    // The instance as it stands, in the server's shape.
    data: (name) => get(name)?.data ?? null,
    has: (name) => !!get(name),
    // Lays the server's newer copy of an instance over this one.
    replace(raw) {
      add(raw);
    },
    form(name, enchantmentName) {
      return get(name)?.data.forms[enchantmentName]?.form ?? null;
    },
    // A form or sign by name, the way a timer's `while` reads it.
    holds(name, formOrSign) {
      const object = get(name);
      if (!object) return false;
      return holdsNow({ spec: object.spec, data: object.data }, formOrSign);
    },
    // Sends a shift as of `at`, looked at from `now`, setting date traits
    // first (engine.rb#apply_at!). Passed over when an enchantment it would
    // move has moved since `at`: the later change stands. Answers whether
    // anything moved, and the transitions and timer fires it set off, for the
    // hearth to act on.
    apply(name, { shift = null, traits = {}, at, now = at }) {
      const object = get(name);
      if (!object) return { moved: false, superseded: false, transitions: [], fires: [] };

      at = Math.min(at ?? now, now);
      const declared = shift ? object.spec.shifts[shift] : null;
      const { result, out } = change(object, now, (ctx) => {
        const superseded = (declared?.routes || []).some((route) => {
          const since = parse(ctx.data.forms[route.enchantment]?.since);
          return since != null && since > at;
        });
        if (superseded) return "superseded";

        Object.entries(traits || {}).forEach(([trait, value]) => writeTrait(ctx, trait, value));
        const moved = declared ? runShift(ctx, shift, at) : false;
        return moved || Object.keys(traits || {}).length > 0 ? "moved" : "unchanged";
      });
      return { moved: result === "moved", superseded: result === "superseded", ...out };
    },
    // Looks at every instance again as of `now`: timers that came due go off.
    tick(now) {
      const out = { transitions: [], fires: [] };
      Array.from(byName.values()).forEach((object) => change(object, now, () => null, out));
      return out;
    },
    // The soonest moment anything is due, across every instance.
    nextWake() {
      const all = Array.from(byName.values()).map((object) => parse(object.data.wake?.at)).filter((m) => m != null);
      return all.length ? Math.min(...all) : null;
    },
    cooling(name, shiftName, at) {
      const object = get(name);
      const shift = object?.spec.shifts[shiftName];
      return !!shift && cooling({ data: object.data }, shift, at);
    },
    snapshot() {
      return Array.from(byName.values()).map((object) => ({ name: object.name, data: clone(object.data) }));
    },
  };
}

export { EARLY_MS, SKIP_LIMIT };
