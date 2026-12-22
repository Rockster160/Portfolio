// Asks the wall calendar's idle rule about the moments someone is or isn't
// using it, and prints each answer as JSON for calendar_wall_spec.rb.
const { wallIdle, IDLE_MS } = await import(
  "../../app/javascript/src/agenda_cal/calendar_wall.js"
);

const now = 10 * IDLE_MS;
const ask = (overrides) =>
  wallIdle({ now, lastTouchAt: 0, modalOpen: false, pendingEdits: 0, ...overrides });

const out = {
  untouched:        ask({}),
  just_touched:     ask({ lastTouchAt: now - 1000 }),
  one_second_short: ask({ lastTouchAt: now - IDLE_MS + 1000 }),
  at_the_limit:     ask({ lastTouchAt: now - IDLE_MS }),
  modal_open:       ask({ modalOpen: true }),
  edit_waiting:     ask({ pendingEdits: 1 }),
};

process.stdout.write(JSON.stringify(out, null, 2));
