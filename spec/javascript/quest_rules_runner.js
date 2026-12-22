// Drives the quest board rules through the board's real uses — wishes that
// become tomorrow's collecting, a shovel whose health outlives the day and is
// topped up by rocks, a quest that only exists in November — and prints JSON
// for quest_rules_spec.rb.

const path = require("path");

const Q = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "pages", "quests", "rules.js",
));

// Local wall-clock times; the board's reset hour is 4am.
const at = (y, mo, d, h = 12, mi = 0) => new Date(y, mo - 1, d, h, mi);
const NOV3 = at(2026, 11, 3, 21);
const NOV4 = at(2026, 11, 4, 12);

function board() {
  const wish = Q.newItem({ id: "wish", ...Q.parseQuickAdd("Wish on 20 stars") });
  wish.target = { mode: "fixed", value: Q.parseQuickAdd("Wish on 20 stars").target };
  const collect = Q.newItem({
    id: "collect", name: "Collect {n} stars", target: { mode: "ref", item: "wish", when: "yesterday" },
  });
  const shovel = Q.newItem({ id: "shovel", name: "Shovel", reset: "never", target: { mode: "none" } });
  const rock = Q.newItem({
    id: "rock", name: "Rock", target: { mode: "none" },
    effects: [{ on: "tap", kind: "add", item: "shovel", amount: 8 }],
    hooks: [{ on: "tap", kind: "event", name: "Rock", notes: "rock {n}" }],
  });
  const mushrooms = Q.newItem({
    id: "mush", name: "Collect {n} mushrooms", target: { mode: "fixed", value: 5 },
    schedule: { days: [], months: [11], startDate: "", endDate: "", from: "", to: "" },
    hooks: [{ on: "complete", kind: "invocation", invoke: "mushrooms_done" }],
  });
  return { settings: { resetHour: 4 }, items: [wish, collect, shovel, rock, mushrooms], counts: {}, log: [] };
}

const cases = {};
const visibleIds = (b, now) => b.items.filter(i => Q.isVisible(b, i, now)).map(i => i.id);

// Quick add pulls the number out as the target and leaves {n} in its place.
cases.quick_add = Q.parseQuickAdd("Wish on 20 stars");
cases.quick_add_plain = Q.parseQuickAdd("Feed the cat");

// Icon search words leave the count out of the name.
cases.icon_query_n = Q.iconQuery("Collect {n} stars");
cases.icon_query_typed = Q.iconQuery("Wish on 20 stars");
cases.icon_query_plain = Q.iconQuery("Feed the cat");

// Game day: 1:30am still belongs to the previous day.
cases.game_day_before_reset = Q.dayKey(Q.gameDate(at(2026, 11, 5, 1, 30), 4));
cases.game_day_after_reset = Q.dayKey(Q.gameDate(at(2026, 11, 5, 4, 0), 4));

// Stars: no wishes yesterday → no collecting today.
{
  const b = board();
  cases.stars_none = visibleIds(b, NOV4);

  // Wish on 14 stars at 9pm on the 3rd, and 2 more after midnight (still the 3rd).
  const wish = Q.findItem(b, "wish");
  Q.tap(b, wish, NOV3, 14);
  Q.tap(b, wish, at(2026, 11, 4, 1), 2);
  cases.stars_wished = Q.countOf(b, wish, Q.gameDate(NOV3, 4));
  const collect = Q.findItem(b, "collect");
  const nov4 = Q.gameDate(NOV4, 4);
  cases.stars_next_day = {
    visible: visibleIds(b, NOV4),
    target:  Q.resolveTarget(b, collect, nov4),
    name:    Q.displayName(collect, Q.resolveTarget(b, collect, nov4)),
    wishes_reset: Q.countOf(b, wish, nov4),
  };

  // Collecting stops at the target.
  Q.tap(b, collect, NOV4, 99);
  cases.stars_capped = { count: Q.countOf(b, collect, nov4), again: Q.tap(b, collect, NOV4) };
}

// Wishing caps at 20 and the 20th tap is the one that completes.
{
  const b = board();
  const wish = Q.findItem(b, "wish");
  Q.tap(b, wish, NOV4, 19);
  cases.wish_19_done = Q.isDone(b, wish, Q.gameDate(NOV4, 4));
  Q.tap(b, wish, NOV4);
  cases.wish_20_done = Q.isDone(b, wish, Q.gameDate(NOV4, 4));
}

// Shovel and rock: the rock adds 8 to a shovel that never resets; holding the
// rock takes its 8 back; a reset zeroes the shovel and is itself undoable.
{
  const b = board();
  const shovel = Q.findItem(b, "shovel");
  const rock = Q.findItem(b, "rock");
  const rockEntry = Q.tap(b, rock, NOV3);
  Q.tap(b, rock, NOV3);
  Q.tap(b, shovel, NOV3);
  const nov4 = Q.gameDate(NOV4, 4);
  cases.shovel = {
    next_day:   Q.countOf(b, shovel, nov4),
    rock_today: Q.countOf(b, rock, nov4),
    hook:       rockEntry.hooks[0],
  };

  Q.tap(b, rock, NOV4);
  const undone = Q.undo(b, rock, NOV4);
  cases.shovel.after_rock_undo = Q.countOf(b, shovel, nov4);
  cases.shovel.undone_hooks = undone.hooks.length;
  // Yesterday's rock taps are a closed period — nothing left to undo today.
  cases.shovel.second_rock_undo = Q.undo(b, rock, NOV4);

  // Holding the shovel takes back its own tap, not the rock's 8s.
  Q.undo(b, shovel, NOV4);
  cases.shovel.after_shovel_undo = Q.countOf(b, shovel, nov4);

  Q.resetItem(b, shovel, NOV4);
  cases.shovel.after_reset = Q.countOf(b, shovel, nov4);
  Q.undo(b, shovel, NOV4);
  cases.shovel.after_reset_undo = Q.countOf(b, shovel, nov4);
}

// Mushrooms: daily, November only; the invocation fires on the completing tap.
{
  const b = board();
  const mush = Q.findItem(b, "mush");
  cases.mush_october = Q.isVisible(b, mush, at(2026, 10, 31, 12));
  cases.mush_november = Q.isVisible(b, mush, NOV4);
  // 2am on Dec 1 is still Nov 30's game day.
  cases.mush_dec1_2am = Q.isVisible(b, mush, at(2026, 12, 1, 2));
  const first = Q.tap(b, mush, NOV4, 4);
  const last = Q.tap(b, mush, NOV4);
  cases.mush_hooks = { first: first.hooks.length, last: last.hooks.map(h => [h.invoke, h.data.action]) };
  cases.mush_tomorrow = Q.countOf(b, mush, Q.gameDate(at(2026, 11, 5, 12), 4));
}

// Time windows and days of the week.
{
  const night = { days: [], months: [], startDate: "", endDate: "", from: "18:00", to: "" };
  cases.window_evening = Q.scheduleMatches(night, at(2026, 11, 4, 19), Q.gameDate(at(2026, 11, 4, 19), 4), 4);
  cases.window_after_midnight = Q.scheduleMatches(night, at(2026, 11, 5, 2), Q.gameDate(at(2026, 11, 5, 2), 4), 4);
  cases.window_noon = Q.scheduleMatches(night, at(2026, 11, 4, 12), Q.gameDate(at(2026, 11, 4, 12), 4), 4);

  // Nov 4 2026 is a Wednesday (3).
  const weds = { days: [3], months: [], startDate: "", endDate: "", from: "", to: "" };
  cases.days_weds = Q.scheduleMatches(weds, NOV4, Q.gameDate(NOV4, 4), 4);
  cases.days_thu = Q.scheduleMatches(weds, at(2026, 11, 5, 12), Q.gameDate(at(2026, 11, 5, 12), 4), 4);
}

// A condition on another quest's progress.
{
  const b = board();
  const gated = Q.newItem({ id: "gated", name: "Bonus", conditions: [{ item: "wish", when: "today", op: "done" }] });
  b.items.push(gated);
  cases.gated_before = Q.isVisible(b, gated, NOV4);
  Q.tap(b, Q.findItem(b, "wish"), NOV4, 20);
  cases.gated_after = Q.isVisible(b, gated, NOV4);
}

// Weekly resets on Monday.
{
  const weekly = Q.newItem({ id: "w", reset: "weekly" });
  cases.weekly_wed = Q.periodKey(weekly, Q.gameDate(NOV4, 4));
  cases.weekly_sun = Q.periodKey(weekly, Q.gameDate(at(2026, 11, 8, 12), 4));
  cases.weekly_mon = Q.periodKey(weekly, Q.gameDate(at(2026, 11, 9, 12), 4));
}

// Prune drops old days and log entries but keeps the never-reset count.
{
  const b = board();
  Q.tap(b, Q.findItem(b, "shovel"), at(2026, 8, 1));
  Q.tap(b, Q.findItem(b, "wish"), at(2026, 8, 1));
  Q.prune(b, NOV4);
  cases.prune = { periods: Object.keys(b.counts), log: b.log.length };
}

// A count-down shovel starts full; a rock's 8 hits take 8 off, and it stops
// at empty rather than going below.
{
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [] };
  const shovel = Q.newItem({ id: "down", target: { mode: "fixed", value: 100 }, reset: "never", countDown: true });
  const rock = Q.newItem({ id: "stone", effects: [{ on: "tap", kind: "add", item: "down", amount: 8 }] });
  b.items.push(shovel, rock);
  const day = Q.gameDate(NOV4, 4);
  const shown = () => Q.shownCount(shovel, Q.countOf(b, shovel, day), Q.resolveTarget(b, shovel, day));
  cases.down_new = shown();
  Q.tap(b, rock, NOV4);
  cases.down_after_rock = shown();
  Q.tap(b, shovel, NOV4, 200);
  cases.down_empty = { shown: shown(), done: Q.isDone(b, shovel, day) };
}

// Setting a count: straight to the number, the shown one for a count-down
// quest, held to the target, logged so a hold walks it back.
{
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [] };
  const shovel = Q.newItem({ id: "down", target: { mode: "fixed", value: 100 }, reset: "never", countDown: true });
  const stars = Q.newItem({ id: "stars", target: { mode: "fixed", value: 20 } });
  b.items.push(shovel, stars);
  const day = Q.gameDate(NOV4, 4);
  const shown = () => Q.shownCount(shovel, Q.countOf(b, shovel, day), Q.resolveTarget(b, shovel, day));
  const entry = Q.setCount(b, shovel, NOV4, 90);
  const afterSet = shown();
  Q.undo(b, shovel, NOV4);
  Q.setCount(b, stars, NOV4, 500);
  cases.set_count = {
    shown: afterSet, hooks: entry.hooks.length, undone: shown(),
    capped: Q.countOf(b, stars, day), same: Q.setCount(b, stars, NOV4, 20),
  };
}

// Effects that reset or set another quest: selling the shovel puts its
// health back to zero, buying one sets it full, and both come back on a hold.
{
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [] };
  const shovel = Q.newItem({ id: "shovel", target: { mode: "fixed", value: 100 }, reset: "never", countDown: true });
  const tally = Q.newItem({ id: "tally", target: { mode: "none" }, reset: "never" });
  const sell = Q.newItem({
    id: "sell", target: { mode: "none" },
    effects: [{ on: "tap", kind: "reset", item: "shovel" }, { on: "tap", kind: "set", item: "tally", value: 3 }],
  });
  const buy = Q.newItem({
    id: "buy", target: { mode: "fixed", value: 2 },
    effects: [{ on: "complete", kind: "set", item: "shovel", value: 60 }],
  });
  b.items.push(shovel, tally, sell, buy);
  const day = Q.gameDate(NOV4, 4);
  const shown = () => Q.shownCount(shovel, Q.countOf(b, shovel, day), Q.resolveTarget(b, shovel, day));
  Q.tap(b, shovel, NOV4, 30);
  const sold = Q.tap(b, sell, NOV4, 4);
  const afterSell = { shovel: shown(), tally: Q.countOf(b, tally, day), changes: sold.changes.length };
  Q.undo(b, sell, NOV4);
  const afterUndo = { shovel: shown(), tally: Q.countOf(b, tally, day) };
  Q.tap(b, buy, NOV4);
  const firstBuy = shown();
  Q.tap(b, buy, NOV4);
  const bought = shown();
  const resold = Q.tap(b, sell, NOV4);
  const again = Q.tap(b, sell, NOV4);
  cases.set_effects = {
    after_sell: afterSell, after_undo: afterUndo, first_buy: firstBuy, bought,
    resold: resold.changes.length, again: again.changes.length,
  };
}

// Talk to every villager around today, fifty days over: a batch quest over
// the talks, whose finishing adds one to a never-resetting counter. Bea only
// lives here on Wednesdays, so she's left out on Thursday.
{
  const talk = (id, days = []) => Q.newItem({
    id, name: `Talk to ${id}`, schedule: { days, months: [], startDate: "", endDate: "", from: "", to: "" },
  });
  const all = Q.newItem({
    id: "all", name: "Talk to everyone",
    target: { mode: "auto", match: "all", conditions: ["ann", "bea", "cal"].map(item => ({ item, when: "today", op: "done" })) },
    effects: [{ on: "complete", kind: "add", item: "fifty", amount: 1 }],
    hooks: [{ on: "complete", kind: "invocation", invoke: "talked_to_all" }],
  });
  const fifty = Q.newItem({ id: "fifty", name: "Talk to all for {n} days", reset: "never", target: { mode: "fixed", value: 50 } });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [talk("ann"), talk("bea", [3]), talk("cal"), all, fifty] };
  const day = Q.gameDate(NOV4, 4);
  const item = id => Q.findItem(b, id);
  const fiftyCount = d => Q.countOf(b, item("fifty"), d);

  Q.tap(b, item("ann"), NOV4);
  Q.tap(b, item("bea"), NOV4);
  const partway = { count: Q.countOf(b, all, day), target: Q.resolveTarget(b, all, day), settle: Q.settleAuto(b, NOV4).fired.length };
  Q.tap(b, item("cal"), NOV4);
  const fired = Q.settleAuto(b, NOV4);
  const again = Q.settleAuto(b, NOV4);
  const tapAuto = Q.tap(b, all, NOV4);
  const doneDay = { done: Q.isDone(b, all, day), fifty: fiftyCount(day) };

  Q.undo(b, item("cal"), NOV4);
  const reversed = Q.settleAuto(b, NOV4).reversed;
  const afterUndo = fiftyCount(day);
  Q.tap(b, item("cal"), NOV4);
  Q.settleAuto(b, NOV4);

  const NOV5 = at(2026, 11, 5, 12);
  const thu = Q.gameDate(NOV5, 4);
  Q.tap(b, item("ann"), NOV5);
  Q.tap(b, item("cal"), NOV5);
  Q.settleAuto(b, NOV5);

  const empty = Q.newItem({ id: "nobody", target: { mode: "auto", match: "all", conditions: [{ item: "bea", when: "today", op: "done" }] } });
  b.items.push(empty);
  const some = Q.newItem({ id: "some", target: { mode: "auto", match: "atLeast", n: 2, conditions: ["ann", "bea", "cal"].map(i => ({ item: i, when: "today", op: "done" })) } });
  const any = Q.newItem({ id: "any", target: { mode: "auto", match: "any", conditions: [{ item: "bea", when: "today", op: "done" }, { item: "ann", when: "today", op: "done" }] } });
  b.items.push(some, any);

  cases.batch = {
    partway, doneDay,
    fired: fired.fired.map(e => e.hooks.map(h => [h.invoke, h.data.action])),
    again: again.fired.length + again.reversed.length,
    tap_auto: tapAuto,
    reversed: reversed.length, after_undo: afterUndo,
    thursday: { target: Q.resolveTarget(b, all, thu), done: Q.isDone(b, all, thu), fifty: fiftyCount(thu) },
    nobody_visible: Q.isVisible(b, empty, NOV5),
    at_least: { count: Q.countOf(b, some, thu), target: Q.resolveTarget(b, some, thu), done: Q.isDone(b, some, thu) },
    any: { target: Q.resolveTarget(b, any, thu), done: Q.isDone(b, any, thu) },
  };
}

// Two batch quests reading each other don't go round forever.
{
  const a = Q.newItem({ id: "a", target: { mode: "auto", match: "all", conditions: [{ item: "b", when: "today", op: "done" }] } });
  const bq = Q.newItem({ id: "b", target: { mode: "auto", match: "all", conditions: [{ item: "a", when: "today", op: "done" }] } });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [a, bq] };
  cases.batch_loop = { done: Q.isDone(b, a, Q.gameDate(NOV4, 4)), fired: Q.settleAuto(b, NOV4).fired.length };
}

// Hidden quests run the board from behind it: every rock mined adds a gem to a
// hidden tally; a hidden batch quest notices three gems and adds a key; a
// chest shows up only once that key is there.
{
  const rock = Q.newItem({
    id: "rock", name: "Mine a rock", target: { mode: "none" },
    effects: [{ on: "tap", kind: "add", item: "gems", amount: 1 }],
  });
  const gems = Q.newItem({ id: "gems", name: "Gems", hidden: true, target: { mode: "none" } });
  const enough = Q.newItem({
    id: "enough", name: "Three gems", hidden: true,
    target: { mode: "auto", match: "all", conditions: [{ item: "gems", when: "today", op: ">=", value: 3 }] },
    effects: [{ on: "complete", kind: "add", item: "key", amount: 1 }],
    hooks: [{ on: "complete", kind: "invocation", invoke: "gems_found" }],
  });
  const key = Q.newItem({ id: "key", name: "Key", hidden: true, target: { mode: "fixed", value: 1 } });
  const chest = Q.newItem({
    id: "chest", name: "Open the chest",
    conditions: [{ item: "key", when: "today", op: "done" }],
  });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [rock, gems, enough, key, chest] };
  const day = Q.gameDate(NOV4, 4);

  const before = visibleIds(b, NOV4);
  Q.tap(b, rock, NOV4, 3);
  const settled = Q.settleAuto(b, NOV4);
  cases.hidden = {
    before,
    after:   visibleIds(b, NOV4),
    gems:    Q.countOf(b, gems, day),
    key:     Q.isDone(b, key, day),
    fired:   settled.fired.map(e => e.hooks.map(h => h.invoke)),
    unhid:   Q.isVisible(b, { ...gems, hidden: false }, NOV4),
  };
}

// Sections: the existing names in the order their quests sit, then renamed,
// reordered and one removed from settings.
{
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [
    Q.newItem({ id: "x", section: "Visitors" }),
    Q.newItem({ id: "y", section: "Dailies" }),
    Q.newItem({ id: "z", section: "Old" }),
    Q.newItem({ id: "w" }),
  ] };
  Q.syncSections(b);
  const first = Q.sectionNames(b);
  const ids = Object.fromEntries(b.sections.map(s => [s.name, s.id]));
  Q.setSections(b, [
    { id: ids.Dailies, name: "Dailies" },
    { id: ids.Visitors, name: "Villagers" },
    { id: "", name: "Long term" },
  ]);
  cases.sections = {
    first,
    after: Q.sectionNames(b),
    items: b.items.map(i => i.section),
  };
}

// A locked bank: a tap does nothing, while a coin's effect and a typed count
// still move it.
{
  const bank = Q.newItem({ id: "bank", name: "Bank", locked: true, target: { mode: "none" } });
  const coin = Q.newItem({
    id: "coin", name: "Find a coin", target: { mode: "none" },
    effects: [{ on: "tap", kind: "add", item: "bank", amount: 5 }],
  });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [bank, coin] };
  const day = Q.gameDate(NOV4, 4);
  const tapped = Q.tap(b, bank, NOV4, 3);
  const afterTap = Q.countOf(b, bank, day);
  Q.tap(b, coin, NOV4);
  const afterCoin = Q.countOf(b, bank, day);
  Q.setCount(b, bank, NOV4, 12);
  cases.locked = {
    tapped,
    after_tap:  afterTap,
    after_coin: afterCoin,
    after_set:  Q.countOf(b, bank, day),
    locked:     Q.isLocked(bank),
    coin:       Q.isLocked(coin),
  };
}

// Turnip prices: the morning's price is asked on the tap and logged as the
// event's notes, with the number itself in the hook's data. A hook with its
// own notes fills `{Price}` in them, and a quest that doesn't ask is as it was.
{
  const A = require(path.resolve(
    __dirname, "..", "..", "app", "javascript", "src", "pages", "quests", "ask.js",
  ));
  const am = Q.newItem({
    id: "am", name: "Turnips AM", ask: "{Price:Numeric}",
    hooks: [
      { on: "complete", kind: "event", name: "Turnips AM", notes: "" },
      { on: "complete", kind: "event", name: "Turnip log", notes: "AM {Price} bells, tap {n}" },
      { on: "complete", kind: "invocation", invoke: "turnips" },
    ],
  });
  const plain = Q.newItem({
    id: "plain", name: "Water flowers", hooks: [{ on: "complete", kind: "event", name: "Water", notes: "" }],
  });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [am, plain] };
  const parsed = A.parse(am.ask);
  const values = { Price: A.coerce("104", parsed.fields[0].type) };
  const entry = Q.tap(b, am, NOV4, 1, { values, text: A.fill(parsed, values) });
  cases.turnips = {
    asks:    A.asks(am),
    fields:  parsed.fields,
    entry:   entry.answers,
    hooks:   entry.hooks.map(h => ({ notes: h.notes, values: h.data.values })),
    plain:   Q.tap(b, plain, NOV4).hooks.map(h => ({ notes: h.notes, values: h.data.values ?? null })),
    no_ask:  A.asks(plain),
  };
  const sel = A.parse('Sold at {Where:Select [Nook\'s Cranny, "Daisy, Mae"]} on {Day:Date} for {Price:Numeric} ({Price})');
  cases.ask_parse = {
    fields: sel.fields,
    filled: A.fill(sel, { Where: "Daisy, Mae", Day: "2026-11-29", Price: 98 }),
    blank:  A.coerce("", "number"),
    junk:   A.coerce("abc", "number"),
    text:   A.coerce("7", "text"),
  };
}

// Snowboys: each one asks whether it came out perfect, and a perfect one adds
// to a hidden tally. Big snowflakes are owed for every perfect snowboy made
// that day or in the three days before it, so perfect ones on consecutive
// days stack, and a snowboy that wasn't perfect owes nothing.
{
  const snowboy = Q.newItem({
    id: "snowboy", name: "Snowboy", ask: "{Perfect:Select [Yes, No]}",
    effects: [{ on: "complete", kind: "add", item: "perfect", amount: 1, if: { label: "Perfect", value: "Yes" } }],
  });
  const perfect = Q.newItem({ id: "perfect", name: "Perfect snowboys", hidden: true, target: { mode: "none" } });
  const flake = Q.newItem({
    id: "flake", name: "Big snowflake",
    target: { mode: "ref", item: "perfect", when: "days", days: 4 },
  });
  const b = { settings: { resetHour: 4 }, counts: {}, log: [], items: [snowboy, flake, perfect] };
  const yes = { values: { Perfect: "Yes" }, text: "Yes" };
  const no = { values: { Perfect: "No" }, text: "No" };
  const day = d => at(2026, 12, d, 12);
  const owed = d => ({
    target:  Q.resolveTarget(b, flake, Q.gameDate(day(d), 4)),
    visible: Q.isVisible(b, flake, day(d)),
  });

  const before = owed(10);
  Q.tap(b, snowboy, day(10), 1, yes);
  const built = owed(10);
  Q.tap(b, snowboy, day(11), 1, yes);
  Q.tap(b, snowboy, day(12), 1, yes);
  const stacked = owed(12);
  Q.tap(b, flake, day(12));
  const tapped = { count: Q.countOf(b, flake, Q.gameDate(day(12), 4)), done: Q.isDone(b, flake, Q.gameDate(day(12), 4)) };
  Q.tap(b, flake, day(12));
  Q.tap(b, flake, day(12));
  const allTapped = Q.isDone(b, flake, Q.gameDate(day(12), 4));
  const lastDay = owed(13);
  const meltingDay = owed(15);
  const gone = owed(16);

  const plain = { settings: { resetHour: 4 }, counts: {}, log: [], items: [
    Q.newItem({ ...snowboy, id: "snowboy" }), Q.newItem({ ...flake }), Q.newItem({ ...perfect }),
  ] };
  Q.tap(plain, plain.items[0], day(10), 1, no);
  const notPerfect = Q.resolveTarget(plain, plain.items[1], Q.gameDate(day(11), 4));

  const undoBoard = { settings: { resetHour: 4 }, counts: {}, log: [], items: [
    Q.newItem({ ...snowboy }), Q.newItem({ ...flake }), Q.newItem({ ...perfect }),
  ] };
  Q.tap(undoBoard, undoBoard.items[0], day(10), 1, yes);
  Q.undo(undoBoard, undoBoard.items[0], day(10));
  const undone = Q.resolveTarget(undoBoard, undoBoard.items[1], Q.gameDate(day(10), 4));

  cases.snowboy = {
    before, built, stacked, tapped, all_tapped: allTapped, last_day: lastDay, melting_day: meltingDay, gone,
    not_perfect: notPerfect, undone,
    answers: [
      Q.answerMatches(snowboy.effects[0], { values: { Perfect: " yes " } }),
      Q.answerMatches(snowboy.effects[0], null),
      Q.answerMatches({ on: "tap" }, null),
    ],
  };
}

// A price typed into the Turnip Prophet card ticks "Turnip Prices PM" off on
// the server, which sends the entry it logged to the open board.
{
  const pm = Q.newItem({ id: "qpm", name: "Turnip Prices PM" });
  const b = { settings: { resetHour: 6 }, items: [pm], counts: {}, log: [] };
  const entry = {
    id: "eserver", item: "qpm", at: 1, changes: [{ item: "qpm", period: "d:2026-12-21", delta: 1 }],
    hooks: [{ kind: "event", state: "sent", eventId: 57850 }],
  };
  const taken = Q.absorb(b, entry);
  const again = Q.absorb(b, entry);
  const done = { settings: {}, items: [pm], counts: { "d:2026-12-21": { qpm: 1 } }, log: [] };
  cases.absorb = {
    taken, again,
    count: b.counts["d:2026-12-21"].qpm,
    log: b.log.map(e => e.id),
    already_done: Q.absorb(done, { ...entry, id: "eother" }),
    already_log: done.log.length,
    missing: Q.absorb({ items: [], counts: {}, log: [] }, entry),
  };
}

process.stdout.write(JSON.stringify({ cases }));
