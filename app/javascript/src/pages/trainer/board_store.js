// One store per trainer board per page, however many things show it: the
// trainer page itself, or several cards of the same plan in one Familiar
// thread. Each store carries its own timers and listeners, so a card drawn
// again joins the one already there.

import TrainerRules from "./rules";
import { createStore } from "../quests/store";
import { Monitor } from "../dashboard/cells/monitor";

const TRAINER_BOARD = {
  empty:      TrainerRules.emptyBoard,
  prepare:    board => TrainerRules.prune(board, new Date()),
  payloadFor: TrainerRules.payloadFor,
  findEntry:  TrainerRules.findFinish,
};

const OPEN = new Map();

export function openBoard(boardId, { onChange, onError }) {
  const key = String(boardId);
  let shared = OPEN.get(key);
  if (!shared) {
    const watchers = new Set();
    const store = createStore({
      boardId:  key,
      handling: TRAINER_BOARD,
      onChange: () => watchers.forEach(w => w.onChange()),
      onError:  message => watchers.forEach(w => w.onError?.(message)),
    });
    shared = { store, watchers };
    OPEN.set(key, shared);
    // Saved from another device, or ticked off by Familiar.
    Monitor.subscribe(`quest-board-${key}`, {
      received: data => {
        if ((data.updated_at || 0) > (store.board.updatedAt || 0)) store.pull();
      },
    });
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState !== "visible") return;
      store.pull();
      store.flush();
    });
  }
  const watcher = { onChange, onError };
  shared.watchers.add(watcher);
  return { store: shared.store, release: () => shared.watchers.delete(watcher) };
}
