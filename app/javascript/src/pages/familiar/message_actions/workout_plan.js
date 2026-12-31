// A workout plan Familiar put in the thread (Familiar::WorkoutPlans). The message
// names the board and nothing more: the card is the board itself, live, so a
// day marked done here is done on the trainer page and on every other card.
import { createPlanView } from "../../trainer/plan_view";
import { openBoard } from "../../trainer/board_store";
import PlanRules from "../../trainer/plan_rules";

// container -> its card, since a message is painted many times and a video
// playing in the card has to survive that.
const DRAWN = new WeakMap();

export function renderWorkoutPlan(container, message) {
  const boardId = message?.metadata?.workout_plan?.board_id;
  if (!boardId) return false;

  const drawn = DRAWN.get(container);
  if (drawn?.boardId === boardId) {
    drawn.view.render();
    return true;
  }
  drawn?.release();

  container.className = "familiar-workout-plan";
  container.innerHTML = `
    <div data-plan></div>
    <div class="wp-card-status">Loading…</div>
    <a class="wp-card-open" href="/quests/${encodeURIComponent(boardId)}" target="_blank" rel="noopener">Open board</a>`;
  const status = container.querySelector(".wp-card-status");

  let view = null;
  const paint = () => {
    view?.render();
    if (PlanRules.hasPlan(store.board)) status.textContent = "";
  };
  const { store, release } = openBoard(boardId, {
    onChange: paint,
    onError:  text => { status.textContent = text; },
  });
  view = createPlanView(container.querySelector("[data-plan]"), { store });
  DRAWN.set(container, { boardId, view, release });
  paint();
  store.pull().then(() => {
    if (!PlanRules.hasPlan(store.board)) status.textContent = "The plan couldn't load.";
  });
  store.flush();
  return true;
}
