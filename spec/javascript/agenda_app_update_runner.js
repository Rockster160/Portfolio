// Asks the Agenda app's update rules about the moments someone is or isn't using it, and prints
// each answer as JSON for agenda_app_update_spec.rb.
const { agendaIdle, reloadDecision, IDLE_MS } = await import(
  "../../app/javascript/src/agenda/app_update.js"
);

const idle = (overrides) =>
  agendaIdle({ idleFor: IDLE_MS, idleMs: IDLE_MS, modalOpen: false, typing: false, pendingEdits: 0, ...overrides });
const decide = (overrides) =>
  reloadDecision({ idle: true, online: true, watching: false, tablet: false, ...overrides });

const out = {
  untouched:          idle({}),
  one_second_short:   idle({ idleFor: IDLE_MS - 1000 }),
  modal_open:         idle({ modalOpen: true }),
  typing:             idle({ typing: true }),
  edit_waiting:       idle({ pendingEdits: 1 }),
  unattended:         decide({}),
  in_use:             decide({ idle: false }),
  offline:            decide({ online: false }),
  in_front:           decide({ watching: true }),
  tablet_in_front:    decide({ watching: true, tablet: true }),
  just_opened:        decide({ idle: false, watching: true, arrived: true }),
  opened_offline:     decide({ idle: false, watching: true, arrived: true, online: false }),
  tablet_in_use:      decide({ watching: true, tablet: true, idle: false }),
};

process.stdout.write(JSON.stringify(out, null, 2));
