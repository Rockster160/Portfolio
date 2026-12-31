// Familiar chat page. Ties together:
//   * Multi-conversation UI (drawer, mode chip, per-thread state) via
//     ConversationManager
//   * Per-conversation offline outbound queue (queue.js + api.js) so
//     sends work even with no reception and drain FIFO when it comes back
//   * localStorage-cached message history (store.js) so cold-open /
//     no-network still renders the last conversation
//   * Realtime updates via MonitorChannel — same rail used by chores,
//     agenda, timers
//   * The Familiar service worker (shell_sync.js) — shell caching and a
//     "syncing" badge in the header
//   * Push notifications (push.js)
//
// Never redraws the whole thread — every update is a granular upsert
// keyed by message id (or `local_id` for pre-server queued sends), per
// the no-DOM-redraw-on-sync rule.

import { Monitor } from "../dashboard/cells/monitor";
import { beingLookedAt, watchLooking } from "./looking";
import {
  loadMessages,
  upsertPersisted,
  olderThanLoaded,
  removePersisted,
  clearAllPersisted,
} from "./store";
import {
  forConversation as queuedForConversation,
  clearAll as clearQueue,
  length as queuedCount,
  removeByLocalId as removeQueued,
} from "./queue";
import { initIdleReload } from "./idle_reload";
import { omenStatusLabel } from "./omen_status";
import { messageTimeLabel } from "./message_time";
import { initOmenStrip } from "./omen_strip";
import { initWaiting } from "./waiting";
import { configure as configureApi, sendMessage, drainQueue } from "./api";
import {
  registerServiceWorker,
  onShellSync,
  requestShellRefresh,
  checkForServiceWorkerUpdate,
} from "./shell_sync";
import {
  ensureFamiliarServiceWorker,
  checkFamiliarNotificationStatus,
  registerFamiliarNotifications,
  unregisterFamiliarNotifications,
  familiarSubscriptionEndpoint,
} from "./push";
import { ConversationManager } from "./conversations";
import { initComposerAttachments } from "./attachments";
import { initVoice } from "./voice/session";
import { initVoiceSettings } from "./voice/settings";
import { answerCall } from "./voice/sources";
import { initImageViewer } from "./image_viewer";
import { setupSlashAutocomplete } from "./slash_commands";
import { TAP_SLOP_PX } from "./chip_taps";
import { autocompleteOpenFor } from "../../emoji_autocomplete";
import { renderMultiSelect } from "./message_actions/multi_select";
import { renderProductionScriptCard } from "./production_script_card";
import { renderSpellDraftCard } from "./spell_draft_card";
import { renderLabelPrintCard } from "./label_print_card";
import { isEditorCard, renderEditorCard } from "./editor_card";
import { renderShellKeys } from "./shell_keys";
import { renderForm } from "./message_actions/form";
import { renderCycleButton } from "./message_actions/cycle_button";
import { renderMessageButtons } from "./message_actions/message_buttons";
import { hasKeyboard } from "../../support/keyboard";

// The Raw notes button, with how long the notes ran when that's known:
// "Raw notes · 33 min".
function notesLabel(seconds) {
  const minutes = Math.round(Number(seconds || 0) / 60);
  if (!seconds) return "Raw notes";
  if (minutes < 1) return "Raw notes · under a minute";
  if (minutes < 60) return `Raw notes · ${minutes} min`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return `Raw notes · ${hours} hr${rest ? ` ${rest} min` : ""}`;
}

// Messages whose buttons are drawn by renderMessageButtons: each one's server
// side settles its own presses (Familiar::MessageButtons, FeatureRequests, CallAsk,
// FeatureBuilder::QuestionCard).
const BUTTON_TALENTS = [
  "familiar_message_buttons",
  "familiar_feature_request",
  "familiar_call_ask",
  "familiar_build_question",
];

// The hint under the Settings notifications button, by state. Four states, and
// only two of them are a preference: `denied` and `unsupported` are the
// browser's answer, so the button goes unusable and the hint carries the
// reason. Kept up here because refreshNotifyBtn runs from listeners that are
// live while the page is still awaiting its service worker, before any line
// further down has run.
const NOTIFY_HINTS = {
  subscribed: "On for this device.",
  unsubscribed: "Off for this device.",
  denied: "Blocked in your browser settings for this site.",
  unsupported: "This browser can't do web push.",
};
import { renderChart } from "./message_actions/chart";
import { renderWorkoutPlan } from "./message_actions/workout_plan";
import { initMessageContextMenu } from "./message_actions/context_menu";
import {
  renderReactions,
  seedReactionRecents,
  repaintReactionIcons,
} from "./message_actions/reactions";
import {
  renderIconValue,
  loadIconPool,
  onIconPoolChanged,
  hydrateInlineIcons,
  repaintInlineIcons,
} from "../../icon_picker";
import { renderMarkdown, renderIconRefs, escapeHtml, escapeAttr } from "./markdown";
import { initFamiliarHero, FACE_STRENGTH } from "./hero";
import { initFamiliarTimers } from "./timers";
import { initHearthRings } from "./rings";
import { initFamiliarProcesses } from "./processes";
import { initRituals } from "./rituals";
import { initFamiliarReminders } from "./reminders";
import { initFamiliarKiosk } from "./kiosk";
import { initChoreHearth, iconNode } from "./chore_hearth";
import { initHearthOmen } from "./hearth_omen";
import { initOwnMoods } from "./own_moods";
import { initHearthDream, paceFromMeta } from "./dream";
import { drawnFace, faceUrlFor } from "./face_url";
import { toggleFamiliarMuted, isFamiliarMuted, alarmStoppedAt } from "./alarm";
import { initSoundToggle } from "./sound_toggle";
import { initReloadCountdown, updateWanted } from "./reload_countdown";
import { pageReady } from "./reload_preflight";
import { playHearthSound } from "./sound";
import { initYellRings } from "./yell_rings";
import { hearthTags } from "./hearth_scope";
import {
  UnreadTracker,
  countsAsUnread,
  paintDrawerBadge,
  initUnreadNotices,
  previewOf,
} from "./unread";
import { ownAppBadge, repaintAppBadge } from "../../support/app_badge";
import { initExternalLinks } from "./external_links";
import { checkForUpdate, hassConnected, onApp, reportIdleAfter } from "../../support/hearth_app";

document.addEventListener("DOMContentLoaded", async () => {
  const app = document.querySelector(".familiar-app");
  if (!app) return;

  initExternalLinks(document, window, { openCard: (path) => openCardLink(path) });

  // Per-node timers that expire the "familiar-msg-live" class after a
  // period of no updates. Declared at the very top of the handler
  // scope so hydrate-time calls into paintMessageNode → markLive can't
  // hit a TDZ error on `liveExpireTimers`. See index.js's earlier
  // reload-clears-cursor work for the semantics.
  const liveExpireTimers = new WeakMap();
  // Fallback window before a live bubble's cursor is dropped when NO further
  // updates arrive. A talent call or a stretch of thinking legitimately runs
  // longer than 15s with no intermediate stream, and the old 15s window made
  // the cursor vanish mid-turn so the reply looked stuck/abandoned. 45s keeps
  // the cursor alive across a normal talent call; a genuinely dead stream still
  // clears within one window. (Familiar also emits a "Hang on, I'll look into
  // it..." interim line before slow talent calls, which resets this timer.)
  const LIVE_EXPIRE_MS = 45000;
  function markLive(node) {
    node.classList.add("familiar-msg-live");
    const prev = liveExpireTimers.get(node);
    if (prev) clearTimeout(prev);
    liveExpireTimers.set(
      node,
      setTimeout(() => {
        node.classList.remove("familiar-msg-live");
        liveExpireTimers.delete(node);
      }, LIVE_EXPIRE_MS),
    );
  }
  function unmarkLive(node) {
    node.classList.remove("familiar-msg-live");
    const t = liveExpireTimers.get(node);
    if (t) {
      clearTimeout(t);
      liveExpireTimers.delete(node);
    }
  }

  // ---------- DOM refs ----------
  const thread = app.querySelector("[data-familiar-thread]");
  // Delegated off the thread, so it survives every repaint the way the other
  // message-action handlers do.
  initImageViewer(thread);
  const loader = app.querySelector("[data-familiar-loader]");
  const composer = app.querySelector("[data-familiar-composer]");
  const input = app.querySelector("[data-familiar-input]");
  // The hands-free session, once the page is set up (see initVoice below).
  let voice = null;
  let hearthVoice = null;
  // Messages the hearth's mic sent, by id, so their replies reach the pet's
  // speech bubble even though they land in another thread.
  const hearthVoiceSent = new Set();
  const originalPlaceholder = input?.getAttribute("placeholder") ?? "";
  // The message being replied to, and the bar that says so. Declared up here
  // with the rest of the composer's handles rather than beside setReplyTarget
  // below: switching threads clears the target, and the drawer can fire that
  // switch while init is still running.
  const replyBar = app.querySelector("[data-familiar-reply-bar]");
  const replyLabel = app.querySelector("[data-familiar-reply-label]");
  let replyTarget = null;
  // True while the user is COMPOSING. In that state we pin to the bottom
  // UNCONDITIONALLY: they're on the newest message and the keyboard must never
  // cover it. This bypasses the atBottom heuristic, which flips false
  // transiently mid-keyboard-animation and was stranding the thread scrolled up
  // under the keyboard.
  //
  // Holding focus is not the same as composing. Clicking anywhere in the thread
  // also focuses the composer — a desktop convenience so you can just start
  // typing — and reading that as "composing" is what dragged a scrolled-up
  // reader to the bottom on EVERY click, including the click that starts a text
  // selection. Every rule below means focus that was reached for.
  let focusedIncidentally = false;
  const composerFocused = () =>
    document.activeElement === input && !focusedIncidentally;
  const status = app.querySelector("[data-familiar-status]");
  const syncBadge = app.querySelector("[data-familiar-sync]");
  const reloadBtn = app.querySelector("[data-familiar-reload]");
  // Settings-modal controls, and the dialogs render OUTSIDE `.familiar-app` — an
  // `app.querySelector` finds nothing here.
  const notifyBtn = document.querySelector("[data-familiar-notify]");
  const notifyHint = document.querySelector("[data-familiar-notify-hint]");
  const jumpBtn = app.querySelector("[data-familiar-jump]");
  const jumpCount = app.querySelector("[data-familiar-jump-count]");
  const heroEl = app.querySelector("[data-familiar-hero]");
  const sleepChip = app.querySelector("[data-familiar-sleep-chip]");
  const sleepText = app.querySelector("[data-familiar-sleep-text]");
  // Assigned right after handleSend is defined (below) — declared here so
  // handleSwitch (which can fire before the hero is mounted on the first
  // render) doesn't hit a TDZ error.
  let familiarHero = null;
  // The hearth's standing-omen bubble + pet shuffle. Null until it is wired
  // after the hero exists; the omen handlers below guard with `?.`.
  let hearthOmen = null;
  let ownMoods = null;
  // The pet's thought bubble on a hearth (familiar/dream.js). Fed alongside
  // hearthOmen, so declared beside it for the same reason.
  let hearthDream = null;
  // Same reason: hydrateForConversation runs during init and feeds this, well
  // before the mount point below exists. Null on every page but the kiosk.
  let familiarKiosk = null;
  const tpl = app.querySelector("[data-message-tpl]");

  const sendUrl = app.dataset.sendUrl;
  const messagesUrl = app.dataset.messagesUrl;
  const csrfUrl = app.dataset.csrfUrl || "/familiar/csrf";
  const conversationsUrl = app.dataset.conversationsUrl;
  const claudeSessionsUrl = app.dataset.claudeSessionsUrl;
  const monitorChannel = app.dataset.monitorChannel;

  // Whatever THIS thread's companion is called. Server-rendered from the active
  // conversation's theme and repointed by applyFamiliarTheme on every switch, so
  // any copy that names the pet ("… is asleep") reads it from here rather than
  // hardcoding one companion's name.
  //
  // The fallback walks to the account's own default pet rather than a literal.
  // Naming the wrong companion is the one thing this must never do, and a
  // hardcoded "Byte" in a Suki thread is exactly that.
  const familiarName = () =>
    app.dataset.familiarName ||
    familiarThemes[app.dataset.defaultFamiliarTheme]?.name ||
    "Your familiar";

  // Every pet's name, colour, icons and faces, rendered once from
  // Familiar::Themes (see FamiliarHelper#familiar_themes_json). Keyed by theme, and
  // includes pets with no open thread — the drawer rows and face warming both
  // need those.
  const familiarThemes = (() => {
    try {
      return JSON.parse(app.dataset.familiarThemes || "{}");
    } catch (e) {
      return {};
    }
  })();

  // This user's own pet, worn by any thread that isn't a Familiar one.
  const defaultFamiliarTheme = app.dataset.defaultFamiliarTheme || "byte";

  // The face a pet settles back to. Declared up here because applyFamiliarTheme
  // resets to it on every conversation switch, well before the sleep/wake block
  // that also uses it.
  const DEFAULT_WAKE_EXPRESSION =
    document.querySelector("[data-familiar-hero]")?.dataset.familiarAwakeExpression ||
    "happy";

  configureApi({ sendUrl, csrfRefreshUrl: csrfUrl });

  // ---------- bootstrap ----------
  const bootstrap = loadBootstrap();
  const initialConversationId =
    bootstrap.conversation?.id ??
    Number(app.dataset.initialConversationId || 0) ??
    null;

  // The thread the URL asked for, if any. #show honours it too, so on a normal
  // reload this agrees with what the server rendered — it's read here so an
  // explicit link still wins over this browser's last-viewed thread.
  const urlConversationId =
    Number(new URLSearchParams(location.search).get("conversation_id")) || null;

  // The wall tablet. It has no drawer, so it is only ever on one thread — and
  // it takes the server's, not this browser's last-viewed one, which on a
  // device that also opens the chat would be whatever was read there last.
  const isKiosk = app.dataset.kiosk === "true";
  // The Hearth app installs its own updates only while nobody is at the screen.
  if (isKiosk) reportIdleAfter(60_000);

  // The cache-buster a hard reload navigates with has done its job once the
  // page is up. Left in the address, every later reload of this screen would
  // wait on the server instead of opening from the kept copy.
  if (new URLSearchParams(location.search).has("_bust")) {
    const clean = new URL(location.href);
    clean.searchParams.delete("_bust");
    history.replaceState(history.state, "", clean.toString());
  }

  // Who's looking. Both people see the same reaction list, stamped with the
  // reactor's id, so this is the only thing that says which one is theirs.
  const currentUserId = Number(app.dataset.familiarUserId) || null;

  // Icons are page-load furniture here, not a lazy extra. `[hicon Fae]` in a
  // reply, a tapback pill and the `:name` autocomplete all resolve a name
  // SYNCHRONOUSLY, so a pool that shows up later leaves references rendered as
  // bare words. Fetched once at boot, then repainted whenever it changes —
  // IconPool keeps itself current off the chores broadcast, so an upload or a
  // delete lands here without a reload, the same as on every other page.
  function repaintIcons() {
    repaintInlineIcons(thread);
    repaintReactionIcons(thread);
  }
  loadIconPool().then(repaintIcons);
  onIconPoolChanged(repaintIcons);

  // The six on the tapback row, most-recently-used. Server-resolved so the
  // padding rule lives in one place; every react response replaces it.
  try {
    seedReactionRecents(JSON.parse(app.dataset.reactionRecents || "[]"));
  } catch (_e) {
    // A malformed attribute just means the row falls back to the defaults.
  }

  // ---------- conversation manager ----------
  //
  // ConversationManager owns the drawer + name/mode chip + create/rename/
  // archive/adopt flows. When the user switches, `handleSwitch` rebuilds
  // the visible thread from the new conversation's cache + refetches
  // history from the server. Everything else in this file works against
  // whatever `currentConversationId` currently is.
  let currentConversationId = initialConversationId;
  let messages = [];
  let atBottom = true;
  let unreadCount = 0;
  // Something readable has landed in the thread on screen since the last time
  // the server was told this conversation was read.
  //
  // The server's unread count only ever moves on `POST .../read`, and that only
  // fired when a conversation was OPENED. A message arriving in the thread
  // already in front of you was therefore read by the person and never by the
  // record: `last_read_at` stayed put, the count kept climbing, and every later
  // push stamped the home-screen icon with a number for messages that had been
  // sitting on screen for hours. Conversation 21 was holding six of them.
  let unseenInCurrent = false;
  let hasMore = true;
  let loadingOlder = false;
  // Declared up here (not next to scrollToBottom) because hydrateForConversation
  // runs during init BEFORE the scroll section and calls scrollToBottom, which
  // reads stickRaf — a `let` down there would be in its TDZ and throw.
  let stickRaf = 0;
  // Until when a deliberate jump to an older message is protected from every
  // rule that pins the thread to the bottom. A timestamp rather than a flag
  // because the thing being suppressed is a moment — the smooth scroll and the
  // layout settling under it — and a flag would need something to clear it.
  let revealUntil = 0;
  const REVEAL_GUARD_MS = 1000;
  // Until when the jump button stays hidden after being tapped. Mid-glide the
  // thread is legitimately not at the bottom, so the button would reappear
  // halfway through the journey it was asked for — which reads as the tap not
  // having worked, and invites the second tap that started this. Cleared early
  // by a real gesture (they took the wheel back) and made irrelevant by the
  // glide landing.
  let jumpingUntil = 0;
  const JUMP_GUARD_MS = 1200;
  // Until when the keyboard is still arriving, and a reader who was at the
  // bottom when it started should be kept there.
  //
  // This used to be `composerFocused()` — a STATE, and one that lasts until
  // something takes focus away. Type a message, then scroll up to read: the
  // composer still holds focus, and every rule below that consulted it pinned
  // the thread back to the bottom. On iOS that fires constantly, because
  // visualViewport emits a scroll event as you scroll, which re-measures the
  // app height, which re-pins. Clicking a message to select text landed there
  // too. That is the phantom scroll.
  //
  // It is a MOMENT, the way revealUntil and jumpingUntil are, and it is only
  // ever opened for somebody already at the bottom — see the focus handler.
  // Nothing here moves a reader who wasn't; the keyboard animation is the only
  // thing it exists to survive.
  let composePinUntil = 0;
  const COMPOSE_PIN_MS = 700;
  const pinningToCompose = () => Date.now() < composePinUntil;
  // Coalesces the growth-observer's re-pins into one write per frame (see the
  // MutationObserver in the scroll section). Declared here for the same TDZ
  // reason as stickRaf.
  let pinRaf = 0;
  // A conversation load (first paint or a drawer switch) must land pinned to
  // the newest message. The `atBottom` heuristic can't be trusted mid-load —
  // clearing the previous thread emits a scroll event that reads "not at
  // bottom" before the new messages lay out — so a switched-into thread used
  // to strand at the top (and then auto-load older, keeping it there).
  // `stickThroughLoad` keeps the pin asserted across the whole load (initial
  // render, network refetch, late layout) and is released the instant the user
  // scrolls or the load settles. Same TDZ reason for living up here: hydrate
  // reads it during init.
  let stickThroughLoad = false;
  let stickThroughLoadTimer = 0;
  // Sleep/queue state — declared early for the same TDZ reason (hydrate and
  // conversation switches can read them before the sleep section runs).
  let channelConnected = false;
  let sleepUntil = bootstrap.familiar_sleep?.sleep_until || null; // ISO string or null
  let sleepWake = bootstrap.familiar_sleep?.wake_string || null; // "8:00 AM" or null
  let sleepReason = bootstrap.familiar_sleep?.reason || null; // "gpt_outage" or null
  let oldestLoadedId = null;

  // Per-conversation unread-in-drawer counters. Only tracks conversations
  // OTHER than the currently visible one — the visible one uses
  // `unreadCount` (bottom-of-thread jump button) instead.
  //
  // Counts settled message IDS, not broadcasts: see unread.js for why a plain
  // tally ran away during a long Claude turn.
  const drawerBadge = document.querySelector("[data-familiar-drawer-badge]");
  // The conversation list answers this once it exists, below. The drawer can
  // render while that list is still being built, so the tracker can't reach
  // for it directly.
  let isMutedConversation = () => false;
  const drawerUnread = new UnreadTracker({
    onChange: () => {
      const total = drawerUnread.total();
      paintDrawerBadge(drawerBadge, total);
      repaintAppBadge();
    },
    isMuted: (id) => isMutedConversation(id),
  });
  // Familiar is the only page that knows a real number, so it takes the icon over.
  // `ownAppBadge` also repaints on open and on every return to the foreground —
  // which is the part that was missing: onChange fires on a CHANGE, and opening
  // the app with nothing unread is not a change from nothing unread, so a badge
  // a push left behind had nothing to clear it.
  ownAppBadge(() => drawerUnread.total());
  // The kiosk is a pinned single-conversation display with no thread and no
  // header, and it can't be switched away from — a card about another
  // conversation there is something nobody can act on. `initUnreadNotices`
  // with no root returns a no-op notifier, which is exactly right.
  const unreadNotices = initUnreadNotices({
    root: isKiosk ? null : document.querySelector("[data-familiar-notices]"),
    onOpen: (convId, messageId) => {
      // switchTo is a no-op when it's already the open thread, and hydrate
      // mounts cached messages synchronously — so by the time it returns, the
      // bubble is either in the DOM or further back than the loaded window.
      convoManager?.switchTo(convId);
      revealMessage(messageId);
    },
  });

  // Conditions still standing open, along the bottom of the hero. An omen keeps
  // ONE bubble for as long as it is open and a thread moves on around it — the
  // strip is what stops an outstanding thing being lost by scrolling past. Same
  // jump the unread notices use: switch if it's in another thread, then reveal.
  const omenStrip = initOmenStrip({
    root: isKiosk ? null : document.querySelector("[data-familiar-omen-bar]"),
    onJump: (omen) => {
      convoManager?.switchTo(omen.conversation_id);
      revealMessage(omen.message_id);
    },
    // The mic row (Familiar::CallAsk): the question is posted again, and shown.
    onAct: async (omen) => {
      const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
      try {
        const res = await fetch(`/familiar/omens/${omen.id}/act`, {
          method:      "POST",
          credentials: "same-origin",
          headers:     { Accept: "application/json", "X-CSRF-Token": csrf },
        });
        if (!res.ok) throw new Error(`http_${res.status}`);
        const asked = await res.json();
        convoManager?.switchTo(asked.conversation_id);
        revealMessage(asked.message_id);
      } catch (e) {
        console.warn("[familiar] omen action failed", e);
      }
    },
  });
  omenStrip.setOmens(bootstrap.omens || []);

  const waiting = initWaiting({
    button: app.querySelector("[data-familiar-waiting-open]"),
    screen: app.querySelector("[data-familiar-waiting]"),
    buildMessage: () => newMessageNode(),
    paintMessage: (node, message) => paintMessageNode(node, message),
    onJump: (convId, messageId) => goToMessage(convId, messageId),
    initialCount: bootstrap.waiting_count || 0,
  });

  const convoManager = new ConversationManager({
    conversationsUrl,
    claudeSessionsUrl,
    initialConversationId,
    pinnedConversationId:
      urlConversationId ?? (isKiosk ? initialConversationId : null),
    initialConversations: bootstrap.conversations || [],
    onSwitch: (id) => handleSwitch(id),
    prefillComposer: (text, opts = {}) => {
      input.value = text;
      autosize();
      if (opts.focus !== false) {
        input.focus();
        try {
          const end = input.value.length;
          input.setSelectionRange(end, end);
        } catch (_) {}
      }
    },
    // Drawer actions that auto-send (e.g. adopt) route through the same
    // sendMessage pipeline the composer uses, but target an explicit
    // conversation id so the command lands in the right thread even if
    // the user is currently viewing a different one.
    sendCommand: (convId, body) => sendMessageTo(convId, body),
    unreadFor: (id) => drawerUnread.countFor(id),
    // Every refetch of the list carries fresh server-side counts. Re-seeding
    // from them is what catches a session up after it's been backgrounded.
    onConversations: (list) =>
      drawerUnread.seedAll(list, { except: currentConversationId }),
    onMuteChange: (id) => drawerUnread.reset(id),
  });
  isMutedConversation = (id) => convoManager.isMuted(id);

  // ConversationManager may pick a different currentId from localStorage
  // (user's last-viewed conversation) than the server-rendered bootstrap
  // one (which is the user's most-recently-active). Sync `currentConversationId`
  // to the manager's decision, and only seed with bootstrap messages when
  // they actually belong to that conversation — otherwise we'd seed the
  // active thread with a stale sibling's messages.
  currentConversationId = convoManager.currentId ?? initialConversationId;
  const bootstrapMessages =
    bootstrap.conversation &&
    bootstrap.conversation.id === currentConversationId
      ? bootstrap.messages || []
      : [];

  // Seed the badges from what the server counted, BEFORE hydrating — hydrate
  // clears the thread being opened, and seeding after it would put a count back
  // on the one conversation that's being read right now.
  //
  // This is the half that was missing: unread lived only in the page, so a
  // reload started at zero and anything that arrived while the app was closed
  // was never counted at all.
  drawerUnread.seedAll(convoManager.conversations, { except: currentConversationId });

  hydrateForConversation(currentConversationId, bootstrapMessages);

  // A card's link (a spell draft's) lands here with the card's message named:
  // shown once, then dropped from the URL so a reload doesn't jump back to it.
  const urlMessageId =
    Number(new URLSearchParams(location.search).get("message_id")) || null;
  if (urlMessageId) {
    if (currentConversationId === urlConversationId) {
      requestAnimationFrame(() => revealMessage(urlMessageId));
    }
    try {
      const url = new URL(location.href);
      url.searchParams.delete("message_id");
      history.replaceState(history.state, "", url);
    } catch (_) {}
  }

  // ---------- rendering primitives ----------

  const timeFmt = new Intl.DateTimeFormat(undefined, {
    hour: "numeric",
    minute: "2-digit",
  });

  function formatTime(iso) {
    if (!iso) return "";
    try {
      return timeFmt.format(new Date(iso));
    } catch {
      return "";
    }
  }

  function cssEscape(s) {
    return typeof CSS !== "undefined" && CSS.escape
      ? CSS.escape(s)
      : s.replace(/"/g, '\\"');
  }

  function selectorForId(id) {
    return `[data-message-id="${cssEscape(String(id))}"]`;
  }
  function selectorForLocal(local) {
    return `[data-local-id="${cssEscape(String(local))}"]`;
  }

  function nodeForServerMessage(message) {
    const localId = message?.metadata?.local_id;
    if (localId) {
      const local = thread.querySelector(selectorForLocal(localId));
      if (local) return local;
    }
    return thread.querySelector(selectorForId(message.id));
  }

  // What comes back from a send is normally the server's ECHO of the message
  // just sent, so it inherits the entry's local_id and takes over the
  // optimistic bubble.
  //
  // A Rails slash command is usually the exception (`/feature` is not: its
  // request is kept as the person's message, and comes back as the echo). It
  // stores no outbound record, and what it returns is a different message
  // entirely: an inbound system acknowledgement. Stamping the local_id onto that told the client
  // the ack WAS the echo, so it repainted the optimistic "/reset" bubble into
  // an ack — and the broadcast of the same ack, which carries no local_id,
  // mounted a second one beside it - two identical bubbles for one row.
  function adoptSendResponse(entry, message) {
    if (message?.direction === "outbound") {
      message.metadata = {
        ...(message.metadata || {}),
        local_id: entry.local_id,
      };
      return message;
    }
    // Not an echo. The command left no bubble of its own on purpose, so drop
    // the optimistic one and let the reply mount on its own id.
    thread.querySelector(selectorForLocal(entry.local_id))?.remove();
    return message;
  }

  function newMessageNode() {
    return tpl.content.firstElementChild.cloneNode(true);
  }

  // Whose words a bubble carries, phrased the way the reply chip says it.
  // Mirrors Familiar::ThreadReply#author: the server stamps the durable copy when
  // the reply is sent, and this is the same answer a moment earlier, for the
  // chip that has to appear before any send exists.
  function replyAuthorFor(message) {
    const meta = message?.metadata || {};
    if (meta.kind === "familiar_relay")
      return meta.source === "relay_copy"
        ? "You"
        : meta.relay_peer?.name || "them";
    return message.direction === "outbound" ? "You" : familiarName();
  }

  // The quoted stub above a reply's body. Same painter for a server message and
  // for the optimistic bubble, so a reply doesn't lose the thing it's answering
  // for the second between send and echo.
  function paintQuote(node, quote) {
    const el = node.querySelector("[data-quote]");
    if (!el) return;
    el.hidden = !quote;
    if (!quote) return;
    el.dataset.quoteId = String(quote.id || "");
    el.querySelector("[data-quote-author]").textContent = quote.author || "";
    el.querySelector("[data-quote-text]").textContent = quote.excerpt || "";
  }

  function paintMessageNode(node, message, opts = {}) {
    const live = opts.live === true;
    node.dataset.messageId = String(message.id);
    // Raw body stashed for the long-press "Copy full message" action — the
    // rendered bubble is markdown-HTML, so this preserves the exact source.
    node.dataset.fullBody = message.body || "";
    if (message?.metadata?.local_id)
      node.dataset.localId = String(message.metadata.local_id);
    const kind = message?.metadata?.kind;
    // Preserve the familiar-msg-live class across className rewrite — CSS
    // gates the cursor / pulse animations on it, and losing it here
    // would visually stop the animation for one paint cycle every WS
    // update on a live-streaming bubble.
    const wasLive = node.classList.contains("familiar-msg-live");
    node.className = [
      "familiar-msg",
      `familiar-msg-${message.direction}`,
      `familiar-msg-${message.state}`,
      kind ? `familiar-msg-kind-${kind}` : null,
    ]
      .filter(Boolean)
      .join(" ");
    if (wasLive) node.classList.add("familiar-msg-live");
    // Cancel ✕ only on messages still held server-side (Familiar asleep). Once
    // it dispatches (sent/delivered) it's out of the user's hands.
    const cancelBtn = node.querySelector("[data-msg-cancel]");
    if (cancelBtn)
      cancelBtn.hidden = !(
        message.direction === "outbound" && message.state === "queued"
      );
    const bodyEl = node.querySelector("[data-body]");

    // Cross-user relay attribution: a bridged message carries `relay_peer`
    // (the OTHER household's Familiar — name/theme/icon). Incoming relays show
    // that avatar+name alone. The sender-side copy also carries `relay_from`
    // (your own Familiar) and renders "yours → theirs", so it doesn't read as
    // something the partner's Familiar said. The bubble is tinted for whichever
    // Familiar is speaking rather than the default inbound tint.
    // Activity-chip footnote: which talent ran and the args it ran with. Only
    // level-1 actions carry one - they leave no checklist row, so this is the
    // only record of what happened.
    const detailEl = node.querySelector("[data-activity-detail]");
    if (detailEl) {
      const detail = message?.metadata?.detail;
      detailEl.hidden = !detail;
      // Icon references, and nothing else — the rest is escaped. This is the
      // arguments a talent ran with, not prose, so it gets the narrow pass rather
      // than full markdown: an underscore in a chore name is an underscore.
      detailEl.innerHTML = detail ? renderIconRefs(detail) : "";
    }

    const peer = message?.metadata?.relay_peer;
    const relayFrom = message?.metadata?.relay_from;
    const peerEl = node.querySelector("[data-peer]");
    if (peerEl) {
      const fromIconEl = peerEl.querySelector("[data-peer-from-icon]");
      const arrowEl = peerEl.querySelector("[data-peer-arrow]");
      const outgoing = Boolean(peer && relayFrom?.icon);
      if (peer && (peer.name || peer.icon)) {
        peerEl.hidden = false;
        const iconEl = peerEl.querySelector("[data-peer-icon]");
        if (iconEl) iconEl.src = peer.icon || "";
        const nameEl = peerEl.querySelector("[data-peer-name]");
        if (nameEl) nameEl.textContent = peer.name || "";
        if (fromIconEl) {
          fromIconEl.hidden = !outgoing;
          if (outgoing) fromIconEl.src = relayFrom.icon;
        }
        if (arrowEl) arrowEl.hidden = !outgoing;
        node.dataset.peerTheme =
          (outgoing ? relayFrom.theme : peer.theme) || "";
      } else {
        peerEl.hidden = true;
        if (fromIconEl) fromIconEl.hidden = true;
        if (arrowEl) arrowEl.hidden = true;
        node.removeAttribute("data-peer-theme");
      }
    }

    // Who a long-press would be answering, and whether that answer leaves the
    // house. Stamped on the node so the menu and the reply bar read one answer
    // instead of each deriving its own from metadata.
    node.dataset.replyAuthor = replyAuthorFor(message);
    // Gated on the SAME linkage the server routes by (Familiar::ThreadReply), not
    // just on there being a peer identity to name. A bubble carrying Moss's
    // name but neither link is one the server can't send anywhere, and offering
    // "Reply to Moss" over it is a promise it then quietly breaks.
    const routable = Boolean(
      message?.metadata?.relay_twin || message?.metadata?.relay_id,
    );
    const replyPeer =
      kind === "familiar_relay" && routable ? peer?.name || "" : "";
    if (replyPeer) node.dataset.replyPeer = replyPeer;
    else delete node.dataset.replyPeer;

    paintQuote(node, message?.metadata?.reply_to);

    // Kind-dispatch for body content rendering.
    //   claude          → thoughts collapsible + markdown-lite final body
    //   system          → markdown-lite (fenced code, inline code, bold, italic)
    //   shell           → server pre-rendered HTML (ANSI colours already
    //                     converted to <span> by AnsiHtml.convert)
    //   speak          → plain text (Incantation responses are pre-shaped)
    //   default         → textContent (user sends, unclassified inbound)
    if (kind === "claude") {
      renderThoughts(
        node.querySelector("[data-thoughts]"),
        message.metadata && message.metadata.thoughts,
        message.state,
      );
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else if (kind === "system") {
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else if (kind === "production_script") {
      // A script to approve: its code in a scrolling box, Approve / Skip under
      // it. Widened like a form, because code is read across, not down.
      renderProductionScriptCard(bodyEl, message);
      node.classList.add("familiar-msg-has-script");
    } else if (kind === "spell_draft") {
      // A drafted Arcana change to approve: the diff in a scrolling box,
      // Approve / Reject under it. Widened for the same reason as a script.
      renderSpellDraftCard(bodyEl, message);
      node.classList.add("familiar-msg-has-script");
    } else if (kind === "label_print") {
      // A QR label to print: the label as it will come out, Print and Cancel under it.
      renderLabelPrintCard(bodyEl, message);
    } else if (kind === "spell_draft_note") {
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else if (kind === "shell") {
      bodyEl.innerHTML = message.body || "";
      if (message.state === "streaming") renderShellKeys(bodyEl, message);
    } else if (kind === "speak") {
      // A Incantation reply is opened empty and `streaming` while the command runs,
      // because `Incantation.speak` executes the whole Arcana chain inline and a
      // house command takes as long as the house takes. Same pulsing bubble a
      // Familiar turn shows, for the same reason: a stalled command and one that
      // never sent look identical otherwise. It carries no steps, and
      // renderSteps with none is exactly the bare "Thinking".
      if (message.state === "streaming") {
        bodyEl.innerHTML = renderSteps(null);
        node.classList.add("familiar-msg-stepping");
      } else {
        bodyEl.textContent = message.body || "";
      }
    } else if (kind === "action-request") {
      renderActionRequest(bodyEl, message);
      // A file being edited is read across like code, so it gets a script's width.
      if (isEditorCard(message)) node.classList.add("familiar-msg-has-script");
    } else if (kind === "action_chip") {
      // Small centered status pill (e.g. "Check-in: Good", "What now?")
      // marking a quick-action tap. Not a real message from either side;
      // CSS gives it a distinct centered chip look.
      bodyEl.textContent = message.body || "";
    } else if (kind === "familiar_activity") {
      // A trusted talent ran WITHOUT a confirmation checkbox (e.g. a reminder
      // was scheduled). Reads as an activity receipt - a centered pill,
      // clearly not a message - via CSS. Markdown because receipts bold the
      // thing they acted on, and rendering that literally showed the asterisks.
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else if (kind === "familiar_notice") {
      // A banner from Arcana or a lookout (Familiar::Notice): the receipt's pill, led
      // by its own glyph instead of the ✓, with the time inside it because the
      // usual stamp row is hidden on a pill and "arrived home" needs a when.
      const meta = message.metadata || {};
      const time = formatTime(message.created_at);
      bodyEl.innerHTML =
        `<span class="familiar-notice-icon" aria-hidden="true">${escapeHtml(meta.icon || "🔔")}</span>` +
        `<span class="familiar-notice-text">${renderMarkdown(message.body || "")}</span>` +
        (time ? `<span class="familiar-notice-time">${escapeHtml(time)}</span>` : "");
      if (meta.color) node.style.setProperty("--notice-accent", meta.color);
      else node.style.removeProperty("--notice-accent");
    } else if (
      kind === "familiar_reply" ||
      kind === "familiar" ||
      kind === "familiar_receipt" ||
      kind === "familiar_relay"
    ) {
      // Every Familiar inbound message renders as markdown so **bold**,
      // bulleted lists, and inline code all look right. `familiar_reply`
      // is set by ProposalBuilder on replies that carry a checklist;
      // `familiar` is Mac's default kind for a plain reply; `familiar_receipt`
      // is the post-execution "Done ✓ ..." summary. All same treatment.
      //
      // While the turn is still running the body is only a placeholder, so
      // the bubble shows what Familiar is DOING instead — see renderSteps. The
      // class is what swaps the typing cursor for the step pulse; className
      // was rebuilt above, so it lasts exactly one paint, which is right.
      if (message.state === "streaming") {
        bodyEl.innerHTML = renderSteps(message?.metadata?.steps);
        node.classList.add("familiar-msg-stepping");
      } else {
        bodyEl.innerHTML = renderMarkdown(message.body || "");
      }
    } else if (kind === "omen") {
      // A standing condition - something outstanding until it's dealt with.
      // Markdown for the same reason every other Familiar bubble gets it, and
      // because the wording is the caller's: a spell writing "**gate** is
      // open" means the bold.
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else if (kind === "watch") {
      // Watch bubbles carry a `wait_label` while running, then a plain
      // markdown completion body once done. Render markdown either way.
      bodyEl.innerHTML = renderMarkdown(message.body || "");
    } else {
      bodyEl.textContent = message.body || "";
    }

    // A summary of notes taken out loud opens the notes it came from.
    const notesBtn = node.querySelector("[data-notes-open]");
    if (notesBtn) {
      const notesId = message?.metadata?.notes_id;
      notesBtn.hidden = !notesId;
      notesBtn.textContent = notesLabel(message?.metadata?.notes_seconds);
      if (notesId) notesBtn.dataset.notesId = String(notesId);
      else delete notesBtn.dataset.notesId;
    }

    // Watch messages that are still running get a subtle animated dot
    // next to their label so the user can see the task is live, not
    // stuck. Once state flips to delivered/failed, the class comes off.
    const waitLabel = message?.metadata?.wait_label;
    if (kind === "watch" && message.state === "streaming" && waitLabel) {
      node.classList.add("familiar-msg-watching");
    } else {
      node.classList.remove("familiar-msg-watching");
    }

    // An omen's own state: `familiar-msg-omen-open` / `-resolved` drive the tint
    // and the corner marker, and the line underneath carries only what the
    // bubble can't show by itself (see omen_status.js). Both classes come off
    // for every other kind, because className was rebuilt above from `kind`
    // alone and a repaint has to be able to move a bubble from open to
    // resolved.
    const omenEl = node.querySelector("[data-omen]");
    const status = kind === "omen" ? omenStatusLabel(message?.metadata?.omen, formatTime) : null;
    node.classList.toggle("familiar-msg-omen-open", status?.state === "open");
    node.classList.toggle("familiar-msg-omen-resolved", status?.state === "resolved");
    if (omenEl) {
      omenEl.textContent = status?.text || "";
      omenEl.hidden = !status?.text;
    }

    // A turn that wrote to long-term lore gets a small brain in the corner.
    // remember/forget are silent by design — nothing about them appears in the
    // prose — and silent shouldn't mean the person has no way of knowing their
    // record just changed.
    node.classList.toggle("familiar-msg-kept", !!message?.metadata?.kept);

    // If this message carries a Familiar proposal checklist, mount (or
    // re-mount) the multi-select renderer below the body. Idempotent —
    // each paint clears the container and re-renders from message.metadata.
    if (
      message?.metadata?.talent_name === "familiar_proposals" ||
      message?.metadata?.talent_name === "familiar_relay_answer" ||
      message?.metadata?.talent_name === "familiar_reminders_manage"
    ) {
      let checklistEl = node.querySelector("[data-familiar-checklist]");
      if (!checklistEl) {
        checklistEl = document.createElement("div");
        checklistEl.setAttribute("data-familiar-checklist", "");
        bodyEl.parentNode.insertBefore(checklistEl, bodyEl.nextSibling);
      }
      renderMultiSelect(checklistEl, message);
    }

    // An editable form (Familiar::FormAction). Its own container, since a message
    // carries one action and this is never mixed with a checklist.
    if (message?.metadata?.talent_name === "familiar_form") {
      let formEl = node.querySelector("[data-familiar-form]");
      if (!formEl) {
        formEl = document.createElement("div");
        formEl.setAttribute("data-familiar-form", "");
        bodyEl.parentNode.insertBefore(formEl, bodyEl.nextSibling);
      }
      // Widens the bubble (see .familiar-msg-has-form). A form is a data-entry
      // surface, not a sentence — several fields, long option labels, and a
      // native date picker that won't render below a certain width. Added
      // after the className rebuild above, which would wipe it.
      node.classList.add("familiar-msg-has-form");
      renderForm(formEl, message);
    }

    // One button, for the next block of a work/break cycle. Same mount pattern
    // as the two above: a message carries exactly one action, so these never
    // coexist.
    if (message?.metadata?.talent_name === "familiar_timer_cycle") {
      let cycleEl = node.querySelector("[data-familiar-cycle]");
      if (!cycleEl) {
        cycleEl = document.createElement("div");
        cycleEl.setAttribute("data-familiar-cycle", "");
        bodyEl.parentNode.insertBefore(cycleEl, bodyEl.nextSibling);
      }
      renderCycleButton(cycleEl, message);
    }

    // Buttons a spell put under a message, each invoking a spell, a feature
    // request's Approve / Open feature, and how to listen to a call the Mac
    // noticed. Same mount pattern; a message carries exactly one action.
    if (BUTTON_TALENTS.includes(message?.metadata?.talent_name)) {
      let buttonsEl = node.querySelector("[data-familiar-message-buttons]");
      if (!buttonsEl) {
        buttonsEl = document.createElement("div");
        buttonsEl.setAttribute("data-familiar-message-buttons", "");
        bodyEl.parentNode.insertBefore(buttonsEl, bodyEl.nextSibling);
      }
      renderMessageButtons(buttonsEl, message);
    }

    // A chart Familiar drew (Familiar::Charts). Not an action - nothing waits on it -
    // but the same mount pattern, under the body.
    if (message?.metadata?.chart) {
      let chartEl = node.querySelector("[data-familiar-chart]");
      if (!chartEl) {
        chartEl = document.createElement("div");
        chartEl.setAttribute("data-familiar-chart", "");
        bodyEl.parentNode.insertBefore(chartEl, bodyEl.nextSibling);
      }
      // Wide like a form: a chart squeezed to sentence width is unreadable.
      node.classList.add("familiar-msg-has-form");
      renderChart(chartEl, message);
    }

    // A workout plan, tapped off right in the thread.
    if (message?.metadata?.workout_plan) {
      let planEl = node.querySelector("[data-familiar-workout-plan]");
      if (!planEl) {
        planEl = document.createElement("div");
        planEl.setAttribute("data-familiar-workout-plan", "");
        bodyEl.parentNode.insertBefore(planEl, bodyEl.nextSibling);
      }
      node.classList.add("familiar-msg-has-form");
      renderWorkoutPlan(planEl, message);
    }

    // `[hicon Fae]` anywhere in the bubble — the body it just wrote AND the
    // tool-preview line above. One call on the whole node after the kind
    // dispatch rather than inside each branch; the pass is a no-op when there's
    // nothing to fill.
    hydrateInlineIcons(node);

    // Tapbacks. Every message takes one — theirs, yours, Familiar's, a receipt —
    // so the only thing stamped here is which one is already yours, for the
    // long-press menu to show as picked. The pill row itself is rebuilt from
    // the message on every paint.
    const reactions = Array.isArray(message?.metadata?.reactions)
      ? message.metadata.reactions
      : [];
    const own = reactions.find((r) => Number(r.user_id) === currentUserId);
    if (own) {
      node.dataset.myReaction = own.emoji;
    } else {
      delete node.dataset.myReaction;
    }
    renderReactions(node.querySelector("[data-reactions]"), message, {
      userId: currentUserId,
      onNotice: (msg) => surfaceLocal(msg),
    });

    // Time / attachments / state apply to every kind — used to live inside
    // renderThoughts by mistake, which meant non-claude messages had blank
    // times and unpainted attachments.
    // The date rides along once the message isn't today's - a thread is
    // scrollback, and a bare clock on a bubble from Tuesday reads as this
    // morning. See ./message_time.
    const stamp = node.querySelector("[data-time]");
    stamp.textContent = messageTimeLabel(message.created_at);
    // It is a `<time>`, so the machine-readable half belongs on it too, and it
    // is what a hover shows.
    if (message.created_at) stamp.dateTime = message.created_at;
    // Raw ISO stamp so reorderActiveTail can sort settled messages by
    // effective "sent" time. Claude responses have their created_at
    // bumped on finalisation (touch_created_at); action-requests keep
    // their original — so a decided action ends up ABOVE the response
    // even when the response finished streaming first.
    if (message.created_at) node.dataset.createdAt = message.created_at;
    renderAttachments(
      node.querySelector("[data-attachments]"),
      message.attachments,
    );
    node.querySelector("[data-state]").textContent = renderState(message);
    // Read by the long-press menu to decide whether to offer Retry. Only your
    // own message, and only one that actually failed — everything else has
    // either been answered or is still on its way.
    if (message.direction === "outbound" && message.state === "failed") {
      node.dataset.retryable = String(message.id);
    } else {
      delete node.dataset.retryable;
    }

    // Tag the node with its "active" role so the tail-reorder pass can
    // float in-flight items to the bottom. A message is active while it's
    // still being produced or is waiting on the user:
    //   * streaming = a response mid-write (Claude typing, shell rolling)
    //   * pending   = an action-request awaiting the user's tap
    // Once it settles (response delivered, action decided), the tag is
    // dropped and the node takes its natural created_at position — which,
    // for finalised Claude responses, is bumped via touch_created_at so
    // the answered action-request ends up sitting ABOVE the response
    // (as if it had "sent" earlier, which is when it actually happened).
    const actionState =
      kind === "action-request"
        ? message?.metadata?.action_state || "pending"
        : null;
    if (message.state === "streaming" && kind !== "action-request") {
      node.dataset.activeKind = "streaming";
    } else if (kind === "action-request" && actionState === "pending") {
      node.dataset.activeKind = "pending";
    } else {
      delete node.dataset.activeKind;
    }

    // Liveness gate for the cursor / pulse animations. Only paints that
    // came from an actual fresh WS event mark the node live (with a
    // 15s auto-expiry). Hydrate/history paints intentionally UNmark it
    // so a stale state:"streaming" from a crashed process doesn't spin
    // forever after a reload.
    if (message.state === "streaming" && live) {
      markLive(node);
    } else if (message.state !== "streaming") {
      unmarkLive(node);
    }
    // Intentional gap: if state === "streaming" and !live, we do NOT
    // call unmarkLive — we just don't refresh the timer. If the node
    // WAS live from a prior WS update, it stays live until the timer
    // expires naturally.
  }

  // Somebody else reacted to a message. With the app open the OS banner is
  // suppressed on purpose (familiar_worker.js drops it whenever a Familiar client is in
  // the foreground), and a reaction has nothing else to announce it — it's a
  // pill that appears somewhere in the scrollback, possibly in another thread,
  // possibly hundreds of pixels up. So it gets the same strip a message in
  // another conversation gets, and tapping it goes to the bubble.
  //
  // Unlike a message notice, this fires for the CURRENT conversation too: the
  // pill can land well outside the viewport. It's skipped only when the bubble
  // is genuinely in front of them, where they just watched it happen.
  function noticeForReaction(reaction, message, convId) {
    if (!reaction || reaction.added !== true) return; // taking one back isn't news
    if (currentUserId != null && Number(reaction.by) === currentUserId) return;
    if (convId === currentConversationId && messageOnScreen(message.id)) return;

    const accessory = document.createElement("span");
    renderIconValue(accessory, reaction.value);
    unreadNotices.notify({
      convId,
      messageId: message.id,
      title:     `${reaction.name || "Someone"} reacted`,
      body:      previewOf(message),
      icon:      convoManager?.chromeFor(convId)?.icon || null,
      accessory,
    });
  }

  // What a Familiar turn is doing, while it's still doing it. The server pushes a
  // line per talent call on the broadcast only (never persisted), so this grows
  // as the turn runs and is gone the moment the real reply replaces it.
  //
  // Every line stays visible rather than swapping in place: a turn that checks
  // the calendar, then the printer, then gives up is a different wait from one
  // that answers straight away, and only the accumulated list tells them apart.
  // The last line is the live one and carries the pulse.
  // `familiar-think-*`, not `familiar-step-*`: the rituals manager already owns
  // `.familiar-step` for its draggable rows, and its flex/padding rules were
  // landing on these.
  function renderSteps(steps) {
    const list = Array.isArray(steps) ? steps.filter(Boolean) : [];
    if (list.length === 0)
      return `<span class="familiar-think-step familiar-think-now">Thinking</span>`;

    return list
      .map((s, i) => {
        const now = i === list.length - 1 ? " familiar-think-now" : "";
        return `<span class="familiar-think-step${now}">${escapeHtml(s)}</span>`;
      })
      .join("");
  }

  function renderThoughts(container, thoughts, state) {
    if (!container) return;
    const list = Array.isArray(thoughts) ? thoughts : [];
    if (list.length === 0) {
      container.hidden = true;
      container.open = false;
      return;
    }
    container.hidden = false;

    const summary = container.querySelector("[data-thoughts-summary]");
    const body = container.querySelector("[data-thoughts-body]");
    if (!summary || !body) return;

    summary.textContent =
      state === "streaming"
        ? `Thinking (${list.length} step${list.length === 1 ? "" : "s"})…`
        : `Thinking (${list.length} step${list.length === 1 ? "" : "s"})`;

    const wasAtBottom =
      body.scrollHeight - body.scrollTop - body.clientHeight < 40;

    body.innerHTML = list
      .map((t) => {
        const type = t && t.type;
        const value = (t && t.value) || "";
        if (type === "tool_use") {
          return `<div class="familiar-thought familiar-thought-tool">🔧 ${escapeHtml(value)}</div>`;
        }
        if (type === "tool_result") {
          return `<div class="familiar-thought familiar-thought-result">${escapeHtml(value)}</div>`;
        }
        return `<div class="familiar-thought familiar-thought-text">${renderMarkdown(value)}</div>`;
      })
      .join("");

    if (state === "streaming") {
      container.open = true;
      if (wasAtBottom) body.scrollTop = body.scrollHeight;
    } else {
      container.open = false;
    }
  }

  // Action-request rendering (permission / plan / question / speak).
  // Reads state + button config out of message.metadata, paints the
  // header/subtitle/body/buttons, wires up tap handlers that POST the
  // user's choice to the server. Idempotent — every re-render (state
  // change, refetch, etc.) rebuilds the whole block cleanly.
  //
  // If metadata.questions is a non-empty array, we render one stacked
  // section per question (AskUserQuestion path). Otherwise we render the
  // flat button row (permission / plan / speak / single question).
  function renderActionRequest(container, message) {
    if (isEditorCard(message)) return renderEditorCard(container, message, submitAction);

    const meta = message.metadata || {};
    const requestId = meta.action_request_id;
    const actionKind = meta.action_kind || "permission";
    const actionState = meta.action_state || "pending";
    const buttons = Array.isArray(meta.buttons) ? meta.buttons : [];
    const questions = Array.isArray(meta.questions) ? meta.questions : [];
    const multi = !!meta.multi_select;
    const title = meta.title || meta.talent_name || "Action";
    const subtitle = meta.subtitle || "";
    const body = message.body || "";
    const decision = meta.action_decision || {};

    // Any card can be put away unanswered, except the ones a hook on the Mac
    // is blocked on - those have their own Deny (ConversationAction#dismissable?).
    const dismissable =
      actionState === "pending" &&
      actionKind !== "permission" &&
      actionKind !== "plan";
    const kindClass = `conversation-action-kind-${actionKind}`;
    const stateClass = `conversation-action-state-${actionState}`;
    const useQuestions = questions.length > 0;

    // Trimmed, because the bubble body is `white-space: pre-wrap`: the newline
    // and indent either side of the card render as a blank line above and
    // below it.
    container.innerHTML = `
      <div class="conversation-action ${kindClass} ${stateClass}" data-request-id="${escapeAttr(requestId)}">
        <div class="conversation-action-head">
          <span class="conversation-action-icon" aria-hidden="true">${escapeHtml(iconForKind(actionKind))}</span>
          <span class="conversation-action-title">${escapeHtml(title)}</span>
          ${dismissable ? `<button type="button" class="conversation-action-dismiss" data-conversation-action-dismiss aria-label="Dismiss" title="Dismiss">×</button>` : ""}
        </div>
        ${subtitle && !useQuestions ? `<div class="conversation-action-subtitle">${escapeHtml(subtitle)}</div>` : ""}
        ${body ? `<div class="conversation-action-body">${renderMarkdown(body)}</div>` : ""}
        ${
          useQuestions
            ? renderQuestionSections(questions, actionState, decision)
            : `<div class="conversation-action-buttons" role="group">${renderButtons(buttons, multi, actionState, decision)}</div>`
        }
        ${
          (useQuestions || multi) && actionState === "pending"
            ? `
          <button type="button" class="conversation-action-submit" data-conversation-action-submit>Submit</button>
        `
            : ""
        }
        ${
          actionState === "decided"
            ? `
          <div class="conversation-action-decided">✓ decided${decision.value ? ` — ${escapeHtml(formatDecision(decision.value))}` : ""}</div>
        `
            : ""
        }
      </div>
    `.trim();

    if (useQuestions) {
      wireQuestionHandlers(container, requestId, questions, actionState);
    } else {
      wireActionHandlers(container, requestId, multi, actionState);
    }
    wireDismiss(container, requestId);
  }

  // The broadcast that follows repaints the card settled, so a tap only has to
  // send it, and put the × back if it didn't land.
  function wireDismiss(container, requestId) {
    const btn = container.querySelector("[data-conversation-action-dismiss]");
    if (!btn || !requestId) return;

    btn.addEventListener("click", async () => {
      if (btn.disabled) return;
      btn.disabled = true;
      try {
        const csrf =
          document
            .querySelector('meta[name="csrf-token"]')
            ?.getAttribute("content") || "";
        const res = await fetch(
          `/familiar/actions/${encodeURIComponent(requestId)}/dismiss`,
          {
            method: "POST",
            credentials: "same-origin",
            headers: { Accept: "application/json", "X-CSRF-Token": csrf },
          },
        );
        if (!res.ok) throw new Error(`http_${res.status}`);
      } catch (_e) {
        btn.disabled = false;
      }
    });
  }

  // Multi-question layout: one panel per question, each with a header,
  // the question text, and its own button group. multiSelect toggles
  // between "tap one" and "tap many + submit".
  function renderQuestionSections(questions, state, decision) {
    const disabled = state !== "pending";
    // Look up previously-decided answers per header so a re-render after
    // decision paints the chosen options.
    const decidedByHeader = new Map();
    if (Array.isArray(decision.value)) {
      decision.value.forEach((ans) => {
        if (ans && ans.header)
          decidedByHeader.set(
            ans.header,
            Array.isArray(ans.answers) ? ans.answers : [ans.answers],
          );
      });
    }

    return `<div class="conversation-action-questions">
      ${questions
        .map((q, idx) => {
          const chosen = decidedByHeader.get(q.header) || [];
          const chosenSet = new Set(chosen.map(String));
          const opts = Array.isArray(q.options) ? q.options : [];
          return `
          <section class="conversation-action-question" data-q-index="${idx}" data-multi-select="${!!q.multiSelect}">
            <div class="conversation-action-question-head">
              <span class="conversation-action-question-header">${escapeHtml(q.header || "Q" + (idx + 1))}</span>
              ${q.multiSelect ? `<span class="conversation-action-question-hint">select any</span>` : ""}
            </div>
            <div class="conversation-action-question-text">${escapeHtml(q.question || "")}</div>
            <div class="conversation-action-question-options">
              ${opts
                .map((o) => {
                  const label = o.label ?? "";
                  const isChosen = chosenSet.has(String(label));
                  const classes = [
                    "conversation-action-btn",
                    "conversation-action-btn-default",
                    isChosen ? "chosen" : "",
                    disabled ? "disabled" : "",
                  ]
                    .filter(Boolean)
                    .join(" ");
                  return `
                  <button type="button" class="${classes}"
                          data-familiar-question-option="${escapeAttr(label)}"
                          ${disabled ? "disabled" : ""}>
                    <span class="conversation-action-btn-label">${escapeHtml(label)}</span>
                    ${o.description ? `<span class="conversation-action-btn-desc">${escapeHtml(o.description)}</span>` : ""}
                  </button>
                `;
                })
                .join("")}
            </div>
          </section>
        `;
        })
        .join("")}
    </div>`;
  }

  // For multi-question, track per-question selection and only enable
  // Submit when every question has ≥1 answer.
  function wireQuestionHandlers(container, requestId, questions, actionState) {
    if (actionState !== "pending" || !requestId) return;

    // selections[i] is a Set of chosen labels for question i.
    const selections = questions.map(() => new Set());

    const sections = Array.from(
      container.querySelectorAll(".conversation-action-question"),
    );
    const submit = container.querySelector("[data-conversation-action-submit]");

    const updateSubmit = () => {
      const allAnswered = selections.every((s) => s.size > 0);
      if (submit) submit.disabled = !allAnswered;
    };
    if (submit) submit.disabled = true; // start off, until every question answered

    sections.forEach((section, i) => {
      const isMulti = section.dataset.multiSelect === "true";
      const optionBtns = Array.from(
        section.querySelectorAll("[data-familiar-question-option]"),
      );

      optionBtns.forEach((btn) => {
        btn.addEventListener("click", () => {
          if (btn.disabled) return;
          const value = btn.dataset.familiarQuestionOption;
          if (isMulti) {
            if (selections[i].has(value)) {
              selections[i].delete(value);
              btn.classList.remove("selected");
            } else {
              selections[i].add(value);
              btn.classList.add("selected");
            }
          } else {
            selections[i].clear();
            selections[i].add(value);
            optionBtns.forEach((b) => b.classList.remove("selected"));
            btn.classList.add("selected");
          }
          updateSubmit();
        });
      });
    });

    submit?.addEventListener("click", () => {
      if (submit.disabled) return;
      submit.disabled = true;
      submit.textContent = "…";
      sections.forEach((s) => {
        Array.from(s.querySelectorAll("[data-familiar-question-option]")).forEach(
          (b) => {
            b.disabled = true;
            b.classList.add("disabled");
          },
        );
      });
      // Wire shape matches Claude Code's AskUserQuestion output format:
      // [{ header, answers: [...] }, ...] — indexed to match questions order.
      const payload = questions.map((q, i) => ({
        header: q.header,
        answers: Array.from(selections[i]),
      }));
      submitAction(requestId, payload, container);
    });
  }

  function iconForKind(kind) {
    switch (kind) {
      case "plan":
        return "📋";
      case "question":
        return "?";
      case "speak":
        return "🎩";
      default:
        return "⚡";
    }
  }

  function renderButtons(buttons, multi, state, decision) {
    const disabled = state !== "pending";
    const chosenSet = new Set(
      Array.isArray(decision.value)
        ? decision.value.map(String)
        : decision.value != null
          ? [String(decision.value)]
          : [],
    );

    return buttons
      .map((b) => {
        const value = b.value ?? b.label;
        const isChosen = chosenSet.has(String(value));
        const variant = b.variant || "default";
        const classes = [
          "conversation-action-btn",
          `conversation-action-btn-${variant}`,
          isChosen ? "chosen" : "",
          disabled ? "disabled" : "",
        ]
          .filter(Boolean)
          .join(" ");
        const description = b.description
          ? `<span class="conversation-action-btn-desc">${escapeHtml(b.description)}</span>`
          : "";
        return `
        <button type="button" class="${classes}" data-conversation-action-value="${escapeAttr(String(value))}" ${disabled ? "disabled" : ""}>
          <span class="conversation-action-btn-label">${escapeHtml(b.label ?? value)}</span>
          ${description}
        </button>
      `;
      })
      .join("");
  }

  function formatDecision(v) {
    if (Array.isArray(v)) {
      // Multi-question shape: [{header, answers}, ...]
      if (v.length && v[0] && typeof v[0] === "object" && "header" in v[0]) {
        return v
          .map(
            (ans) =>
              `${ans.header}: ${Array.isArray(ans.answers) ? ans.answers.join(", ") : ans.answers}`,
          )
          .join(" · ");
      }
      // Flat multi-select array
      return v.join(", ");
    }
    return String(v ?? "");
  }

  function wireActionHandlers(container, requestId, multi, actionState) {
    if (actionState !== "pending" || !requestId) return;

    const btns = Array.from(
      container.querySelectorAll("[data-conversation-action-value]"),
    );
    const submit = container.querySelector("[data-conversation-action-submit]");
    const selected = new Set();

    btns.forEach((btn) => {
      btn.addEventListener("click", () => {
        if (btn.disabled) return;
        const value = btn.dataset.conversationActionValue;
        if (multi) {
          if (selected.has(value)) {
            selected.delete(value);
            btn.classList.remove("selected");
          } else {
            selected.add(value);
            btn.classList.add("selected");
          }
        } else {
          // Optimistic: dim all, mark chosen, disable further taps until the
          // server confirms (or throws).
          btns.forEach((b) => {
            b.disabled = true;
            b.classList.add("disabled");
          });
          btn.classList.add("chosen");
          submitAction(requestId, value, container);
        }
      });
    });

    submit?.addEventListener("click", () => {
      if (submit.disabled) return;
      if (selected.size === 0) return;
      submit.disabled = true;
      submit.textContent = "…";
      btns.forEach((b) => {
        b.disabled = true;
        b.classList.add("disabled");
      });
      submitAction(requestId, Array.from(selected), container);
    });
  }

  async function submitAction(requestId, value, container) {
    try {
      const csrf =
        document
          .querySelector('meta[name="csrf-token"]')
          ?.getAttribute("content") || "";
      const res = await fetch(
        `/familiar/actions/${encodeURIComponent(requestId)}/respond`,
        {
          method: "POST",
          credentials: "same-origin",
          headers: {
            "Content-Type": "application/json",
            Accept: "application/json",
            "X-CSRF-Token": csrf,
          },
          body: JSON.stringify({ value: value }),
        },
      );
      // Already answered somewhere else - another screen, or the server
      // settling it. Trying again can only 409 again, so say so and leave the
      // buttons off; the repaint that settled it brings the real answer.
      if (res.status === 409) {
        container.querySelectorAll(".chosen").forEach((b) => b.classList.remove("chosen"));
        showActionError(container, "Already answered.");
        return;
      }
      if (!res.ok) throw new Error(`http_${res.status}`);
      // The broadcast that follows will repaint the bubble with
      // action_state=decided — nothing to do here.
    } catch (e) {
      // Roll back optimistic state so the user can retry.
      Array.from(
        container.querySelectorAll("[data-conversation-action-value]"),
      ).forEach((b) => {
        b.disabled = false;
        b.classList.remove("chosen", "disabled");
      });
      const sub = container.querySelector("[data-conversation-action-submit]");
      if (sub) {
        sub.disabled = false;
        sub.textContent = "Submit";
      }
      showActionError(container, `Couldn't send: ${e.message}. Tap again.`);
    }
  }

  // One line under the card, replacing any earlier one rather than stacking.
  function showActionError(container, text) {
    container.querySelector(".conversation-action-error")?.remove();
    const err = document.createElement("div");
    err.className = "conversation-action-error";
    err.textContent = text;
    container.appendChild(err);
  }

  // A row that exists so something else has an anchor, and is never drawn:
  // Familiar quick-action invocations post an outbound "message" whose only purpose is
  // to give the Mac somewhere to reply, and an invocation seed is what the reply
  // hangs on. The visible thing is always the reply that comes back.
  //
  // ONE definition, because every path that mounts a node has to ask it and the
  // one that forgot was scrollback — where these surfaced as bubbles the person
  // appeared to have typed. The server subtracts them too now
  // (Message.not_hidden); this stays because the live socket does not.
  function isHiddenMessage(message) {
    return message?.metadata?.hidden === true;
  }

  // `live` distinguishes a paint driven by a fresh WS event (true) from
  // one driven by cache/history hydration (false). Only live paints get
  // to run the "actively streaming" cursor/pulse animations — on reload,
  // a message that the server says is state:"streaming" might be a
  // months-old orphan from a crashed process, and forcing it to spin
  // forever is the runaway-thinking-process bug the user hit.
  function upsertMessage(message, opts = {}) {
    // Drop it silently if it's already mounted; skip mount otherwise.
    if (isHiddenMessage(message)) {
      const existing = nodeForServerMessage(message);
      if (existing) existing.remove();
      return;
    }

    let node = nodeForServerMessage(message);
    if (!node) {
      node = newMessageNode();
      thread.appendChild(node);
    }
    dropDuplicatesOf(message, node);
    paintMessageNode(node, message, opts);
    reorderActiveTail();
  }

  // One node per server message, always.
  //
  // A message reaches the thread by two routes — the HTTP response to a send
  // and the WS broadcast — and the two lookups can resolve differently: one
  // finds the optimistic bubble by local_id, the other mounts a fresh node by
  // server id. Whichever arrives second then paints its own node and the same
  // message is on screen twice. Reconciling on the id here means no future
  // pairing of delivery routes can do that again.
  function dropDuplicatesOf(message, keep) {
    if (message?.id == null) return;

    thread.querySelectorAll(selectorForId(message.id)).forEach((other) => {
      if (other !== keep) other.remove();
    });
  }

  // Reorder the thread so that any "active" message (streaming response
  // or pending action-request) floats to the bottom, with streaming
  // responses above pending action-requests. Settled messages sort by
  // created_at — which, thanks to touch_created_at on finalised Claude
  // responses, places an already-answered action-request ABOVE the
  // response even when the response finished streaming first. Only
  // touches nodes from the first point of divergence onward so scroll
  // position and focus are preserved.
  function reorderActiveTail() {
    const children = Array.from(thread.children);
    const settled = [];
    const streaming = [];
    const pending = [];
    for (const n of children) {
      const kind = n.dataset.activeKind;
      // A streaming node only floats to the bottom while it's actually LIVE
      // (familiar-msg-live, refreshed by fresh WS updates with a ~15s expiry). An
      // orphaned placeholder — a "…" the Mac started streaming but never
      // finalized because the turn errored — loses that class and must fall
      // back to its chronological slot, not stay pinned below newer replies.
      if (kind === "streaming" && n.classList.contains("familiar-msg-live"))
        streaming.push(n);
      else if (kind === "pending") pending.push(n);
      else settled.push(n);
    }
    settled.sort((a, b) => {
      const at = Date.parse(a.dataset.createdAt || "") || 0;
      const bt = Date.parse(b.dataset.createdAt || "") || 0;
      return at - bt;
    });
    const desired = [...settled, ...streaming, ...pending];
    let i = 0;
    while (i < children.length && children[i] === desired[i]) i++;
    for (; i < desired.length; i++) {
      thread.appendChild(desired[i]);
    }
  }

  function upsertQueuedMessage(entry) {
    let node = thread.querySelector(selectorForLocal(entry.local_id));
    if (!node) {
      node = newMessageNode();
      thread.appendChild(node);
    }
    node.dataset.localId = String(entry.local_id);
    node.removeAttribute("data-message-id");
    // Held client-side (offline / channel down) → render as queued, not just
    // "pending", and expose the cancel ✕ so it can be dropped before it fires.
    const held = entry.held === true;
    node.className = `familiar-msg familiar-msg-outbound ${held ? "familiar-msg-queued" : "familiar-msg-pending"}`;
    node.querySelector("[data-body]").textContent = entry.body || "";
    paintQuote(node, entry.metadata?.reply_to);
    // A queued send is almost always this second, but one held offline over a
    // night is exactly the bubble that needs its date.
    const queuedAt = new Date(
      entry.client_ts || entry.queued_at || Date.now(),
    ).toISOString();
    const queuedStamp = node.querySelector("[data-time]");
    queuedStamp.textContent = messageTimeLabel(queuedAt);
    queuedStamp.dateTime = queuedAt;
    // Optimistic image previews (objectURLs) while the send is in flight; the
    // server bubble replaces these with the real attachments on delivery.
    // After a reload the objectURLs are gone but the signed ids survive, so a
    // still-queued image falls back to a placeholder rather than an empty
    // bubble (which is all an image-only send would otherwise be).
    renderAttachments(
      node.querySelector("[data-attachments]"),
      entry.attachments_preview?.length
        ? entry.attachments_preview
        : (entry.attachment_signed_ids || []).map((id) => ({
            id,
            pending: true,
          })),
    );
    node.querySelector("[data-state]").textContent = held ? "queued" : "…";
    const cancelBtn = node.querySelector("[data-msg-cancel]");
    if (cancelBtn) cancelBtn.hidden = !held;
  }

  function markQueuedSending(_local_id) {}

  function markQueuedFailed(local_id, reason) {
    const node = thread.querySelector(selectorForLocal(local_id));
    if (!node) return;
    node.classList.remove("familiar-msg-pending", "familiar-msg-queued");
    node.classList.add("familiar-msg-failed");
    node.querySelector("[data-state]").textContent = `failed: ${reason}`;
  }

  function renderAttachments(container, attachments) {
    if (!container) return;
    const list = Array.isArray(attachments) ? attachments : [];
    const currentIds = Array.from(container.children).map(
      (el) => el.dataset.attachmentId,
    );
    const nextIds = list.map((a) => String(a.id));
    if (currentIds.join(",") === nextIds.join(",")) return;
    container.innerHTML = "";
    list.forEach((a) => container.appendChild(buildAttachment(a)));
  }

  function buildAttachment(a) {
    const wrap = document.createElement("div");
    wrap.className = "familiar-attachment";
    wrap.dataset.attachmentId = String(a.id);
    wrap.dataset.contentType = a.content_type || "";
    const type = (a.content_type || "").split("/")[0];
    if (a.pending) {
      // Uploaded, still waiting on its send — no local preview survived the
      // reload, so stand in for it until the server bubble arrives.
      wrap.classList.add("familiar-attachment-pending");
      wrap.textContent = "file";
    } else if (type === "image") {
      // An <img> carries no size of its own until its bytes land, so the
      // picture is invisible for as long as the network takes and then the
      // bubble snaps to full height, shoving everything above it out of place —
      // mid-read, mid-scroll. The wrap reserves a frame up front and the
      // picture is fitted inside it, so the space it occupies is the same
      // before and after and nothing on screen moves.
      //
      // A GENERIC frame, not the picture's own shape: nothing upstream records
      // one (ActiveStorage's analysis leaves no width/height on these blobs).
      // Fixing the HEIGHT and leaving the width free is what makes one generic
      // frame honest for every aspect ratio — a portrait photo and a doorbell
      // still both fit it uncropped, and a change in width moves nothing.
      wrap.classList.add("familiar-attachment-image");
      // What the picture is of, written when it arrived. The frame already
      // reserves the space so nothing moves; this is what sits IN it while the
      // bytes are coming, instead of a pulsing rectangle. It's also the alt
      // text, which is the same sentence doing the same job for anyone who
      // never gets the picture at all.
      if (a.description) wrap.dataset.description = a.description;
      const img = document.createElement("img");
      img.alt = a.description || a.filename || "";
      img.loading = "lazy";
      const settle = () => {
        wrap.classList.add("familiar-attachment-loaded");
        // The frame no longer grows, so this is belt and braces — but an image
        // finishing load mutates no DOM, so the growth observer can't see it,
        // and pinning costs nothing. Listeners die with the node; no leak.
        pinToBottomSoon();
      };
      img.addEventListener("load", settle);
      // A picture that will never arrive must not hold an empty frame open
      // forever.
      img.addEventListener("error", settle);
      img.src = a.url;
      // Straight from cache, the load event can already have been and gone.
      if (img.complete && img.naturalWidth) settle();
      wrap.appendChild(img);
    } else if (type === "audio") {
      const audio = document.createElement("audio");
      audio.src = a.url;
      audio.controls = true;
      wrap.appendChild(audio);
    } else if (type === "video") {
      const video = document.createElement("video");
      video.src = a.url;
      video.controls = true;
      video.playsInline = true;
      wrap.appendChild(video);
    } else {
      const link = document.createElement("a");
      link.href = a.url;
      link.textContent = a.filename || "file";
      link.download = a.filename || "";
      link.rel = "noopener";
      link.target = "_blank";
      wrap.appendChild(link);
    }
    return wrap;
  }

  function renderState(message) {
    if (message.state === "streaming") return "";
    if (message.direction !== "outbound") return "";
    if (message.state === "pending") return "…";
    if (message.state !== "failed") return "";
    // A failed send while the house is asleep is not the same thing as a send
    // that broke, and the person can do something about exactly one of them.
    // "undelivered" says what's true about their message rather than naming a
    // fault they can't see.
    return message.metadata?.failure === "gpt_outage" ? "undelivered" : "failed";
  }

  // ---------- scroll / jump-button / atBottom bookkeeping ----------

  const NEAR_BOTTOM_PX = 60;
  const LOAD_TRIGGER_PX = 200;

  function measureAtBottom() {
    const gap = thread.scrollHeight - thread.scrollTop - thread.clientHeight;
    return gap < NEAR_BOTTOM_PX;
  }

  // Begin/stop the load-time pin latch (see the declaration up top). Started by
  // hydrateForConversation; released on the first real user gesture or when the
  // bounded timer fires, whichever comes first.
  function beginStickThroughLoad() {
    stickThroughLoad = true;
    if (stickThroughLoadTimer) clearTimeout(stickThroughLoadTimer);
    // Bounded so we never pin forever; long enough to cover the network
    // refetch plus late layout (images, proposal cards) settling in.
    stickThroughLoadTimer = setTimeout(releaseStickThroughLoad, 1500);
  }

  function releaseStickThroughLoad() {
    stickThroughLoad = false;
    if (stickThroughLoadTimer) {
      clearTimeout(stickThroughLoadTimer);
      stickThroughLoadTimer = 0;
    }
  }

  // Pin to the bottom of the thread. "auto" runs a short settle loop that
  // re-pins over the next several frames, so late layout shifts can't
  // strand the newest content below the fold: a just-appended sent message,
  // a proposal checklist rendering in, the composer autosizing back down,
  // the mobile keyboard resizing the thread. A single double-rAF (the old
  // approach) fired once and missed anything that grew a frame later —
  // which is exactly why sending a message kept landing above the fold.
  //
  // The loop self-cancels the instant a real user scroll-up flips `atBottom`
  // false (the thread scroll listener recomputes it), so it never fights an
  // intentional scroll away from the bottom.
  //
  // `force` marks the one case where none of that yielding applies: the person
  // TAPPED the jump button. The smooth path waits two frames and re-checks
  // `atBottom` so an inbound message can't yank a reader who is deliberately
  // scrolling up — but a thread still in MOTION fires scroll events in that
  // window too (momentum from the flick that revealed the button, the tail of
  // an earlier glide), and those recompute the very flag being checked. Every
  // tap made while the thread was moving was therefore dropped on the floor,
  // which is exactly when the button is most likely to be tapped.
  function scrollToBottom(behavior = "auto", { force = false } = {}) {
    atBottom = true;
    if (force) jumpingUntil = Date.now() + JUMP_GUARD_MS;
    clearUnread();
    if (stickRaf) {
      cancelAnimationFrame(stickRaf);
      stickRaf = 0;
    }

    if (behavior === "smooth") {
      const glide = () => {
        if (!atBottom && !force) return;
        atBottom = true;
        thread.scrollTo({ top: thread.scrollHeight, behavior: "smooth" });
      };
      // A forced glide starts inside the gesture, before anything can veto it —
      // issuing it now also supersedes a scroll already in flight rather than
      // letting that one cancel us. The delayed pass still runs, for whatever
      // laid out in the meantime.
      if (force) glide();
      requestAnimationFrame(() => requestAnimationFrame(glide));
      return;
    }

    let frames = 0;
    const step = () => {
      // A real scroll-up stops us fighting — but during a conversation load the
      // atBottom heuristic flickers false while content lays out, so
      // stickThroughLoad keeps us pinning (and re-asserts the flag the growth
      // observer and refetch guard both read).
      if (!atBottom && !stickThroughLoad) {
        stickRaf = 0;
        return;
      }
      if (stickThroughLoad) atBottom = true;
      thread.scrollTop = thread.scrollHeight;
      frames += 1;
      const maxFrames = stickThroughLoad ? 24 : 8;
      stickRaf = frames < maxFrames ? requestAnimationFrame(step) : 0;
    };
    stickRaf = requestAnimationFrame(step);
  }

  function clearUnread() {
    unreadCount = 0;
    updateJumpBtn();
  }

  // Whether a message's bubble is actually in front of them right now. A notice
  // about something they can already see is noise.
  function messageOnScreen(id) {
    const node = thread.querySelector(selectorForId(id));
    if (!node) return false;

    const bubble = node.getBoundingClientRect();
    const view = thread.getBoundingClientRect();
    return bubble.bottom > view.top && bubble.top < view.bottom;
  }

  // Take them to one specific message and mark it — what a notice naming a
  // message has to do when tapped.
  //
  // Every rule that keeps the thread at the bottom has to be called off first,
  // and there are three: the stick loop re-asserts scrollTop for up to 24
  // frames after a conversation load, `stickThroughLoad` re-asserts `atBottom`
  // on top of that, and the growth observer pins on any mutation. All three
  // would drag the reader straight back down from the message they asked for.
  //
  // The highlight is a Web Animations call rather than a class, deliberately: a
  // class is a DOM mutation, the growth observer watches the whole thread for
  // mutations, and pinning to the bottom is precisely what it does about one.
  // A card's link tapped in a reply: the thread it's in, at the card, without
  // leaving the app. False when it can't be found, so the link opens as a page.
  async function openCardLink(path) {
    try {
      const res = await fetch(path, {
        credentials: "same-origin",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok) return false;

      const target = await res.json();
      if (!target.conversation_id) return false;

      convoManager?.switchTo(target.conversation_id);
      if (target.message_id) revealMessage(target.message_id);
      return true;
    } catch (_) {
      return false;
    }
  }

  // The same, for a message that may be further back than what's loaded: opens
  // its thread and pages history in until it's there.
  const JUMP_PAGE = 200;
  const JUMP_PAGES = 15;
  async function goToMessage(convId, id) {
    convoManager?.switchTo(convId);
    if (revealMessage(id)) return true;

    await refetchHistory();
    for (let page = 0; page < JUMP_PAGES; page += 1) {
      while (loadingOlder) await new Promise((resolve) => setTimeout(resolve, 50));
      if (convId !== currentConversationId) return false;
      if (revealMessage(id)) return true;
      if (!hasMore) return false;

      // Nothing older loads while the thread is still pinning itself to its
      // newest message.
      releaseStickThroughLoad();
      const oldest = oldestLoadedId;
      await maybeLoadOlder({ limit: JUMP_PAGE });
      if (oldest === oldestLoadedId) return false;
    }
    return revealMessage(id);
  }

  function revealMessage(id) {
    if (id == null) return false;
    const node = thread.querySelector(selectorForId(id));
    if (!node) return false;

    releaseStickThroughLoad();
    if (stickRaf) {
      cancelAnimationFrame(stickRaf);
      stickRaf = 0;
    }
    // A pin already queued for the next frame would land after this and win.
    if (pinRaf) {
      cancelAnimationFrame(pinRaf);
      pinRaf = 0;
    }
    atBottom = false;
    revealUntil = Date.now() + REVEAL_GUARD_MS;
    updateJumpBtn();

    node.scrollIntoView({ block: "center", behavior: "smooth" });
    node.animate?.(
      [
        { boxShadow: "0 0 0 0 rgba(63, 160, 255, 0)" },
        { boxShadow: "0 0 0 3px rgba(63, 160, 255, 0.65)" },
        { boxShadow: "0 0 0 3px rgba(63, 160, 255, 0.65)" },
        { boxShadow: "0 0 0 0 rgba(63, 160, 255, 0)" },
      ],
      { duration: 1600, easing: "ease-out" },
    );
    return true;
  }

  // Tell the server the open thread has been caught up on, and re-stamp the
  // app icon.
  //
  // "Caught up" needs all three: something new arrived, the window is actually
  // being looked at (in front, not just visible behind other windows), and the
  // thread is scrolled to the bottom. A message that
  // lands while the app is backgrounded, or while they're reading history
  // further up, has NOT been read — marking it would delete the one signal
  // telling them to come back.
  //
  // The badge repaint has to be here rather than only on the tracker's
  // onChange. That fires for conversations the person is NOT in, so by
  // construction it never fires for this one — which is why the icon kept a
  // number that the app itself showed nowhere.
  function markCurrentReadIfCaughtUp() {
    if (!unseenInCurrent || !atBottom) return;
    if (!beingLookedAt()) return;

    unseenInCurrent = false;
    markConversationRead(currentConversationId);
    repaintAppBadge();
  }

  function updateJumpBtn() {
    if (!jumpBtn) return;
    const shouldShow = !atBottom && Date.now() >= jumpingUntil;
    jumpBtn.classList.toggle("visible", shouldShow);
    if (jumpCount)
      jumpCount.textContent = unreadCount > 0 ? String(unreadCount) : "";
  }

  jumpBtn?.addEventListener("click", () => scrollToBottom("smooth", { force: true }));

  thread.addEventListener("scroll", () => {
    atBottom = measureAtBottom();
    if (atBottom) {
      clearUnread();
      // Scrolling down to the newest message is reading it.
      markCurrentReadIfCaughtUp();
    }
    updateJumpBtn();
    if (thread.scrollTop < LOAD_TRIGGER_PX) maybeLoadOlder();
  });

  // A real user gesture during a load means "I want to look up here" — drop the
  // load pin immediately so we stop yanking them back to the bottom. Scroll
  // events alone can't tell us this (our own pin writes fire them too), so we
  // key off the actual input devices.
  ["wheel", "touchmove", "keydown"].forEach((evt) => {
    thread.addEventListener(
      evt,
      () => {
        if (stickThroughLoad) releaseStickThroughLoad();
        // They're steering again — the button belongs to them, not to the
        // glide they've just overridden.
        jumpingUntil = 0;
      },
      { passive: true },
    );
  });

  // Pin one frame from now, once, whenever thread content grows AFTER an
  // explicit scrollToBottom already ran. scrollToBottom only settles for ~8
  // frames; growth that lands later strands below the fold. Two cases the
  // user hit: (1) a multiline message we just sent finishes layout a frame or
  // two late; (2) a streaming inbound Familiar reply arrives as "…" and then
  // expands into a full multi-part message over SECONDS. Gated by `atBottom`,
  // so it never fights an intentional scroll-up. Coalesced via pinRaf so a
  // burst of streaming mutations is one scroll write per frame.
  function pinToBottomSoon() {
    // They just asked to be taken to a specific message. Nothing gets to drag
    // them off it — not even the composer being focused.
    if (Date.now() < revealUntil) return;
    // Through the keyboard arriving, pin even if the atBottom heuristic
    // momentarily reads false (a long message rendering while it animates) —
    // otherwise its tail strands below the fold.
    if ((!atBottom && !pinningToCompose() && !stickThroughLoad) || pinRaf)
      return;
    pinRaf = requestAnimationFrame(() => {
      pinRaf = 0;
      if (atBottom || pinningToCompose() || stickThroughLoad)
        thread.scrollTop = thread.scrollHeight;
    });
  }

  // One observer on the persistent thread node (no per-message bookkeeping,
  // no leak). childList catches appended bubbles; characterData + subtree
  // catch a streaming body growing in place. Setting scrollTop mutates no
  // DOM, so this can't loop on itself.
  if (typeof MutationObserver !== "undefined") {
    new MutationObserver(pinToBottomSoon).observe(thread, {
      childList: true,
      subtree: true,
      characterData: true,
    });
  }

  // Long-press copy used to live here as its own pointerdown/move/up state
  // machine. initMessageContextMenu (below) now owns that gesture and offers
  // Copy full message alongside Copy ID, so both were bound to the same thread
  // and racing on the same hold. Its clipboard fallback and its own success /
  // failure feedback came with it, so copyText and flashToast went too.

  function receiveMessage(message) {
    const wasAtBottom = measureAtBottom();
    const isNew = !nodeForServerMessage(message);
    upsertMessage(message, { live: true });
    if (!isNew) return;
    if (wasAtBottom) {
      scrollToBottom("smooth");
      return;
    }
    // They are reading further up, so nothing moves - the arrow counts instead.
    // `countsAsUnread` rather than a bare direction check, so this number means
    // the same thing the drawer's does: a receipt chip and a reply still being
    // streamed are not something to come back and read.
    if (!countsAsUnread(message)) return;

    unreadCount += 1;
    updateJumpBtn();
  }

  // ---------- conversation switch / hydrate ----------

  // Bootstrap-time & post-switch fill. Clears the DOM, loads cached
  // messages for the target conversation, wires up ordering fields, and
  // kicks a background refetch to pull in anything more recent than the
  // cache. No focus/scroll gymnastics beyond pinning to bottom.
  function hydrateForConversation(convId, seedMessages) {
    // Pin through the whole load before we disturb the thread — clearing it
    // below fires a scroll event that would otherwise flip atBottom false and
    // abort the pin, stranding a switched-into conversation at the top.
    beginStickThroughLoad();
    Array.from(
      thread.querySelectorAll("[data-message-id], [data-local-id]"),
    ).forEach((n) => n.remove());
    messages = loadMessages(convId);
    (seedMessages || []).forEach((m) => {
      messages = upsertPersisted(convId, messages, m);
    });
    oldestLoadedId = messages[0]?.id ?? null;
    hasMore = true;
    unreadCount = 0;
    // Local first so the badge clears on the tap rather than on the round trip,
    // then tell the server so it survives the next reload.
    drawerUnread.clear(convId);
    markConversationRead(convId);
    // Repaint the drawer so its badge for this row clears immediately.
    convoManager?.render();
    updateJumpBtn();

    messages.forEach(upsertMessage);
    queuedForConversation(convId).forEach(upsertQueuedMessage);
    scrollToBottom("auto");

    refetchHistory();
  }

  function handleSwitch(nextId) {
    if (nextId === currentConversationId) return;
    // A session belongs to the thread it was started in.
    voice?.stop();
    currentConversationId = nextId;
    // A quote only means anything beside the thread it came out of.
    setReplyTarget(null);
    hydrateForConversation(nextId, []);
    syncConversationChrome();
  }

  // Everything about the visible thread that ISN'T its messages: whether the
  // hero shows at all, the timer chips, the pet's whole identity, and the URL.
  //
  // Init has to run this too, and forgetting to was a bug: the server used to
  // open whichever thread had the newest message while the client restored the
  // last VIEWED one from localStorage. Those differ any time another thread got
  // a message after you left yours, so reloading a Byte thread painted it in
  // Suki's face, name, colour and favicon until you switched away and back.
  function syncConversationChrome() {
    const convo = convoManager.currentConversation();
    rememberConversationInUrl(currentConversationId);
    familiarHero?.onModeChange(convo?.mode);
    familiarTimers?.setActive();
    familiarProcesses?.setActive();
    // Mood + theme are per-conversation — repaint the pet for the thread we're
    // on so it wears ITS face, not whichever one was painted before.
    if (convo?.mode === "familiar") applyFamiliarTheme(convo);
    else wearDefaultPet();
    updateSleepChip();
  }

  // Park the open thread in the query string so the SERVER opens it on the next
  // load, rather than guessing and being corrected a moment later. That guess
  // is what put Suki's face on a Byte thread for the first paint.
  //
  // `replaceState`, not `pushState`: changing threads isn't a navigation, and
  // stacking them would turn the back button into an undo history for the
  // drawer. The hard-reload button builds its URL off location.href, so it
  // carries the thread through a cache-busting reload too.
  // The kiosk is the exception, and it matters: its URL is one of the service
  // worker's shell paths, and a query string it doesn't recognise drops the
  // page out of the cache-first branch — so writing this would cost the wall
  // tablet the offline boot, to remember a thread it can't switch away from.
  function rememberConversationInUrl(id) {
    if (!id || isKiosk) return;
    try {
      const url = new URL(location.href);
      if (url.searchParams.get("conversation_id") === String(id)) return;
      url.searchParams.set("conversation_id", String(id));
      history.replaceState(history.state, "", url);
    } catch (_) {}
  }

  // A claude or bash thread has no pet of its own, but it still has an avatar,
  // a title and a palette. Leaving the last Familiar thread's there let a Suki
  // conversation rename and recolour the whole app for threads that aren't
  // hers. The server picks the same default when it renders one of these
  // directly (see `familiar_page_theme`).
  function wearDefaultPet() {
    const chrome = familiarThemes[defaultFamiliarTheme];
    if (!chrome) return;

    app.dataset.familiarTheme = defaultFamiliarTheme;
    app.dataset.familiarName = chrome.name;
    document.title = pageTitle(chrome.name);
    paintThemeChrome(defaultFamiliarTheme, chrome.name);
  }

  // A hearth's tab is titled after the hearth, whichever pet it wears.
  function pageTitle(petName) {
    if (app?.dataset.hearth !== "true") return petName;
    return document.querySelector("[data-familiar-convo-name]")?.textContent.trim() || petName;
  }

  // Paint the whole surface + hero for a Familiar conversation's theme. Both the
  // palette (keyed off `.familiar-app[data-familiar-theme]`) and the character (the
  // hero element) have to move together, or a theme change repaints the pet
  // while the surface keeps the old colour. Also restores the thread's stored
  // face. Shared by the conversation switch and a live `/familiar` theme change.
  function applyFamiliarTheme(convo) {
    if (!convo) return;
    const app = document.querySelector(".familiar-app");
    if (app && convo.familiar_theme) app.dataset.familiarTheme = convo.familiar_theme;
    // The pet's name rides on the wire (Conversation#as_wire) rather than
    // being mapped from the theme here, so the client never keeps a second copy
    // of the theme table for a new companion to fall out of date with.
    if (app && convo.familiar_name) {
      app.dataset.familiarName = convo.familiar_name;
      document.title = pageTitle(convo.familiar_name);
      updateSleepChip();
    }
    if (convo.familiar_theme) {
      familiarHero?.setTheme(convo.familiar_theme);
      paintThemeChrome(convo.familiar_theme, convo.familiar_name);
      warmFaces(convo.familiar_theme);
    }
    // Always derived, never inherited: a thread with no stored face used to
    // keep whatever the PREVIOUS thread was wearing, because this only
    // assigned when the incoming conversation had one.
    const expr = convo.familiar_expression;
    familiarWakeExpr =
      expr && expr !== "sleeping" ? expr : DEFAULT_WAKE_EXPRESSION;
    if (!sleepUntil) familiarHero?.setExpression(familiarWakeExpr);
  }

  // The pet's identity outside the hero: both avatars, the composer
  // placeholder, and the browser chrome. Server-rendered for the thread that
  // was open at load, so without this a switch left the previous pet's face in
  // the header and its name in the composer.
  function paintThemeChrome(theme, name) {
    const chrome = familiarThemes[theme];
    if (!chrome) return;

    const label = name || chrome.name;
    document.querySelectorAll("[data-familiar-pet-avatar]").forEach((img) => {
      img.src = chrome.avatar;
      img.alt = label;
    });
    const char = document.querySelector(".familiar-char");
    if (char) char.setAttribute("aria-label", label);
    if (input) input.placeholder = `Say something to ${label}…`;
    // Any static copy that names the pet — modal hints, empty states. The
    // server renders whichever thread you opened into, and switching threads
    // has to move these with it, or Suki's drawer sits there talking about Byte.
    document.querySelectorAll("[data-familiar-name-slot]").forEach((el) => {
      el.textContent = label;
    });

    setLinkHref('link[rel="icon"]', chrome.favicon);
    setLinkHref('link[rel="apple-touch-icon"]', chrome.touch_icon);
    const themeColor = document.querySelector('meta[name="theme-color"]');
    if (themeColor) themeColor.setAttribute("content", chrome.color);
    // The manifest is deliberately left alone. A PWA keeps the name and icon it
    // was installed under; rewriting the link post-load changes nothing on the
    // home screen and only risks a re-prompt.
  }

  function setLinkHref(selector, href) {
    const el = document.querySelector(selector);
    if (el && href) el.setAttribute("href", href);
  }

  // Pull a pet's face set into cache the first time you land on one of its
  // threads, so the hero's first expression change doesn't pop. The page
  // preloads only the thread it opened with — preloading all three up front is
  // forty images most sessions never look at.
  const warmedThemes = new Set();

  function warmFaces(theme) {
    if (warmedThemes.has(theme)) return;
    warmedThemes.add(theme);
    Object.values(familiarThemes[theme]?.faces || {}).forEach((src) => {
      const img = new Image();
      img.decoding = "async";
      img.src = src;
    });
  }

  // ---------- pagination (scroll-to-top loads older) ----------

  function setLoader(state) {
    if (!loader) return;
    if (state === "loading") {
      loader.hidden = false;
      loader.textContent = "loading…";
    } else if (state === "end") {
      loader.hidden = false;
      loader.textContent = "no more messages";
      setTimeout(() => {
        loader.hidden = true;
      }, 1500);
    } else {
      loader.hidden = true;
    }
  }

  async function maybeLoadOlder({ limit = null } = {}) {
    if (loadingOlder || !hasMore || !messagesUrl) return;
    if (!oldestLoadedId) return;
    if (!navigator.onLine) return;
    // Don't auto-page older history while a load is still settling to the
    // bottom — the thread transiently sits at scrollTop 0, which would
    // otherwise kick a fetch that anchors the view up top.
    if (stickThroughLoad) return;

    loadingOlder = true;
    setLoader("loading");

    const prevHeight = thread.scrollHeight;
    const prevScroll = thread.scrollTop;
    const convIdAtStart = currentConversationId;

    try {
      const url = new URL(messagesUrl, location.href);
      url.searchParams.set("before", String(oldestLoadedId));
      if (limit) url.searchParams.set("limit", String(limit));
      url.searchParams.set("conversation_id", String(convIdAtStart));
      const res = await fetch(url.toString(), {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
      });
      if (!res.ok) return;

      const payload = await res.json();
      // Checked AFTER the body is parsed, not before: `res.json()` is its own
      // await, and a switch during it would have slipped past a guard placed
      // above and prepended this thread's history onto a different one.
      if (convIdAtStart !== currentConversationId) return;

      const older = Array.isArray(payload.messages) ? payload.messages : [];
      hasMore = !!payload.has_more;

      if (older.length === 0) {
        setLoader("end");
        return;
      }

      const frag = document.createDocumentFragment();
      older.forEach((m) => {
        // This path builds nodes directly rather than going through
        // upsertMessage — it has to, to prepend the whole page in one insert and
        // keep the scroll anchored — so it carries upsertMessage's guards
        // itself. Both of them: hidden rows are never drawn, and only mounting
        // what isn't already on screen stops any overlap between the fetched
        // page and what is mounted (a repeat call, a refetch that already
        // landed) from rendering the same message twice.
        if (isHiddenMessage(m)) return;
        if (nodeForServerMessage(m)) return;

        const node = newMessageNode();
        paintMessageNode(node, m);
        frag.appendChild(node);
      });
      thread.insertBefore(frag, thread.firstElementChild);

      oldestLoadedId = older[0]?.id ?? oldestLoadedId;

      const newHeight = thread.scrollHeight;
      thread.scrollTop = prevScroll + (newHeight - prevHeight);

      setLoader(hasMore ? "" : "end");
    } catch (_) {
    } finally {
      loadingOlder = false;
      if (hasMore) setLoader("");
    }
  }

  function loadBootstrap() {
    const raw = document.getElementById("familiar-bootstrap")?.textContent;
    if (!raw) return {};
    try {
      return JSON.parse(raw);
    } catch {
      return {};
    }
  }

  // ---------- send ----------

  // Fire a message at a specific conversation without needing the
  // composer. Used by drawer actions (e.g. adopting a Claude session)
  // that want to auto-send a slash command straight at the target
  // thread instead of prefilling the composer for the user to submit.
  // Free the optimistic-preview objectURLs once they're no longer on screen.
  function revokePreviews(entry) {
    (entry?.attachments_preview || []).forEach((p) => {
      if (p?.url && String(p.url).startsWith("blob:"))
        URL.revokeObjectURL(p.url);
    });
  }

  // Tell the server this thread has been looked at, so the count survives a
  // reload and the home-screen badge drops with it.
  //
  // Fire-and-forget: the local badge already cleared on the tap, and a failed
  // read-marker is self-healing — the next time this conversation is opened it
  // gets marked again. Nothing here is worth blocking a switch on, and offline
  // is a normal state for this app.
  function markConversationRead(convId) {
    if (convId == null || !conversationsUrl) return;

    fetch(`${conversationsUrl}/${convId}/read`, {
      method: "POST",
      credentials: "same-origin",
      headers: {
        "Content-Type": "application/json",
        "X-CSRF-Token":
          document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
      },
    }).catch(() => {});
  }

  // `options` is for a send that wants to hear back: extra `metadata` for the
  // server, and `onSent` / `onFailed` once it lands or can't. The voice session
  // uses them to know which message it can still take back.
  function sendMessageTo(convId, body, pending = null, replyTo = null, options = {}) {
    const signedIds = pending?.signed_ids || [];
    const previews = pending?.previews || [];
    if ((!body && signedIds.length === 0) || !convId) return;

    if (body === "/clear" || body === "/clear-local") {
      clearLocalState();
      return;
    }

    const local_id =
      typeof crypto !== "undefined" && crypto.randomUUID
        ? crypto.randomUUID()
        : `l-${Date.now()}-${Math.random().toString(36).slice(2)}`;

    const client_ts = Date.now();

    // Hold Familiar sends while the realtime channel is down: they sit in the
    // queue (visibly, with a cancel ✕) and drain on reconnect, rather than
    // firing into a channel the familiar can't hear. Non-familiar modes keep the old
    // fire-immediately behaviour (offline durability still applies).
    const held = conversationMode(convId) === "familiar" && !channelConnected;

    const entry = {
      local_id,
      conversation_id: convId,
      body,
      client_ts,
      held,
      // Signed ids of images already uploaded to /familiar/uploads. Persisted in
      // the offline queue (plain strings). `attachments_preview` carries local
      // objectURLs for the optimistic bubble only — NOT persisted, since a
      // reloaded page can't resurrect an objectURL (the send still works: the
      // server echoes the real attachment on delivery).
      attachment_signed_ids: signedIds,
      attachments_preview: previews,
      // The whole reply descriptor, not just the id: the optimistic bubble
      // needs the excerpt to draw the quote, and metadata is the one part of an
      // entry the offline queue persists verbatim — so a reply picked, typed
      // and left overnight still knows what it was answering. The server reads
      // the id off it and stamps its own block; nothing else here is trusted.
      metadata: {
        source: "web",
        local_id,
        client_ts,
        conversation_id: convId,
        ...(replyTo ? { reply_to: replyTo } : {}),
        ...(options.metadata || {}),
      },
    };

    sendMessage(
      entry,
      {
        onEnqueued: (e) => {
          if (e.conversation_id !== currentConversationId) return;
          upsertQueuedMessage(e);
          scrollToBottom("auto");
        },
        onSending: (e) => {
          if (e.conversation_id === currentConversationId)
            markQueuedSending(e.local_id);
        },
        onSent: (e, message) => {
          message = adoptSendResponse(e, message);
          // Even for background conversations, persist the resolved message
          // so its cache stays fresh; only paint into the DOM for the
          // currently-visible thread.
          const targetConv = e.conversation_id || currentConversationId;
          messages =
            targetConv === currentConversationId
              ? upsertPersisted(currentConversationId, messages, message)
              : upsertPersisted(targetConv, loadMessages(targetConv), message);
          if (targetConv === currentConversationId)
            upsertMessage(message, { live: true });
          convoManager.bumpActivity(targetConv, message.created_at);
          // The server bubble now carries the real (rails_blob_path) image
          // URLs, so the optimistic objectURLs are done — free them.
          revokePreviews(e);
          options.onSent?.(message);
        },
        onTransientFail: () => {},
        onPermanentFail: (e, reason) => {
          if (e.conversation_id === currentConversationId)
            markQueuedFailed(e.local_id, reason);
          // Give up on the send, give up on its previews — nothing will repaint
          // this bubble again, so holding the objectURLs just leaks them.
          revokePreviews(e);
          options.onFailed?.(reason);
        },
      },
      { hold: held },
    );
  }

  // Mode for a conversation id — from the manager's list, falling back to the
  // active-mode marker for the currently-visible thread.
  function conversationMode(convId) {
    const c = convoManager.conversations?.find((x) => x.id === convId);
    if (c) return c.mode;
    return convId === currentConversationId ? app.dataset.activeMode : null;
  }

  // Cancel ✕ on a held message. Server-queued (real id, Familiar asleep) → ask
  // the server to drop it before the wake-drain; client-held (local only,
  // channel down) → pull it straight out of the local queue.
  thread.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-msg-cancel]");
    if (!btn) return;
    const node = btn.closest(".familiar-msg");
    if (!node) return;
    const msgId = node.dataset.messageId;
    const localId = node.dataset.localId;
    node.remove();
    if (msgId) {
      messages = removePersisted(
        currentConversationId,
        messages,
        Number(msgId),
      );
      cancelServerMessage(msgId);
    } else if (localId) {
      removeQueued(localId);
    }
  });

  async function cancelServerMessage(msgId) {
    try {
      const csrf =
        document
          .querySelector('meta[name="csrf-token"]')
          ?.getAttribute("content") || "";
      await fetch(`/familiar/messages/${encodeURIComponent(msgId)}`, {
        method: "DELETE",
        credentials: "same-origin",
        headers: { "X-CSRF-Token": csrf, Accept: "application/json" },
      });
    } catch (_) {
      /* optimistically removed already; server broadcast reconciles */
    }
  }

  async function handleSend(rawBody) {
    const body = rawBody.trim();
    // An image with no caption is a valid send. Nothing typed AND nothing
    // attached (ready or still going up) is a no-op.
    if (
      !body &&
      !composerAttachments.hasReady() &&
      !composerAttachments.isUploading()
    )
      return;
    input.value = "";
    // Clear any brain-dump capture hint once the idea (or any message) is sent.
    if (originalPlaceholder != null) input.placeholder = originalPlaceholder;
    autosize();
    armIdleFaceReset(); // sending is activity
    // The composer clears instantly, but the send itself waits on any image
    // still uploading — otherwise the caption goes without the picture it was
    // written about, and the chip is stranded in the tray with no explanation.
    if (composerAttachments.isUploading()) await composerAttachments.settled();
    const pending = composerAttachments.commit();
    const replyTo = replyTarget;
    // Cleared BEFORE the send, not after: the await above can hold for as long
    // as an upload takes, and a bar still up in the meantime invites a second
    // message to be typed at a target that's already spoken for.
    setReplyTarget(null);
    sendMessageTo(currentConversationId, body, pending, replyTo);
  }

  // Mount the Familiar hero once the composer + input handles exist. The
  // hero only shows itself on :familiar conversations; the actions menu in the
  // header POSTs to /familiar/quick_action so the resulting message is
  // Familiar-authored rather than a fake user-typed sentence.
  familiarHero = initFamiliarHero({
    hero:       heroEl,
    menu:       app.querySelector("[data-conversation-actions-menu]"),
    menuToggle: app.querySelector("[data-conversation-actions-toggle]"),
    conversationIdFn: () => currentConversationId,
    // The pet's face image for a given theme + expression, resolved off the
    // server-provided face map (fingerprinted paths read from disk), falling back
    // to the nearest face the pet has. This is what lets the hero paint any
    // companion with no per-theme CSS behind it.
    faceUrl: (theme, expression) => faceUrlFor(familiarThemes[theme], expression),
    // Brain-dump: after a bucket is picked, hint in the composer that the next
    // message is the idea being stashed. Reset on send (see handleSend).
    onStashArmed: (category) => {
      const label =
        { me: "Me", home: "Home", work: "Work", anything: "Familiar to sort" }[
          category
        ] || category;
      input.placeholder = `Dump your idea (→ ${label})…`;
      input.focus();
    },
  });

  // Familiar timer chips (top-left under the nav). Server-authoritative countdowns
  // that ride the existing Timer stack; this just renders + reconciles them.
  // The wall surfaces (hearth / kiosk) each carry a "Timer alerts" switch; off
  // means the chips never appear here at all. The chat has no switch and always
  // reports true.
  const familiarTimers = initFamiliarTimers({
    container: app.querySelector("[data-familiar-timers]"),
    // Hearth-only big-countdown surface. Absent on the chat and the plain kiosk,
    // where the corner chips are the whole story.
    banner: app.querySelector("[data-familiar-timer-banner]"),
    hero: familiarHero,
    isFamiliarActiveFn: () => convoManager.currentConversation()?.mode === "familiar",
    enabled: app.dataset.timerAlerts !== "false",
    // On a hearth, which timers it shows: those placed on it or on one of its
    // groups, from its owner, or the household's once it's shared. An "All"
    // hearth shows every one of theirs. Read live, since the groups and the
    // share switch change in place.
    onHearthFn: app.dataset.timerHearthId ? (t) => {
      if (String(t.hearth_id ?? "") === app.dataset.timerHearthId) return true;
      if (String(t.user_id) !== app.dataset.timerHearthOwnerId && app.dataset.timerHearthShared !== "true") return false;
      let tags = [];
      try { tags = JSON.parse(app.dataset.hearthTags || "[]").map((g) => String(g).toLowerCase()); } catch (e) {}
      if (t.familiar && tags.includes("all")) return true;
      return (t.hearth_groups || []).some((g) => tags.includes(String(g).toLowerCase()));
    } : null,
    hearthId: app.dataset.timerHearthId || null,
  });
  app.addEventListener("hearth:placement-changed", () => familiarTimers?.hydrate());

  // Hearth-only status rings, off the hearth-rings stream. No-ops off the hearth
  // — the element is hearth-only, and with no element this neither renders nor
  // subscribes.
  const hearthRings = initHearthRings({
    container: app.querySelector("[data-hearth-rings]"),
    app,
  });

  // The hearth shows a standing omen in the pet's bubble (no strip out here) and
  // has the pet shuffle beside it. No-op off the hearth (no bubble element). Fed
  // the same omen list the strip gets, below.
  hearthOmen = initHearthOmen({
    bubble: app.querySelector("[data-hearth-omen]"),
    hero: familiarHero,
    tags: hearthTags(app),
  });
  hearthOmen.setOmens(bootstrap.omens || []);
  // `Familiar.mood` with no groups: worn by this person's own pet.
  ownMoods = initOwnMoods({ hero: familiarHero, hearth: app.dataset.hearth === "true" });
  ownMoods.setOmens(bootstrap.omens || []);

  // The thought bubble: a dream from Arcana, else a hot chore now and then. Mounted
  // before the chore hearth, which hands it the hearth's items on every paint.
  hearthDream = initHearthDream({
    bubble: app.querySelector("[data-hearth-dream]"),
    hero: familiarHero,
    tags: hearthTags(app),
    hearthIdFn: () => currentConversationId,
    iconFor: iconNode,
    choreDreams: app.dataset.hearthChoreDreams !== "false",
    pace: paceFromMeta(JSON.parse(app.dataset.hearthDreamPace || "{}")),
    dismissedAt: Date.parse(app.dataset.hearthDreamDismissedAt || "") || 0,
  });
  hearthDream.setOmens(bootstrap.omens || []);
  // Yells already standing when the page opens show at once, and stay quiet:
  // a yell's sound is for when it starts, not for every screen that loads.
  // A repeating yell is the exception (yell_rings.js).
  let startingYells = [];
  try { startingYells = JSON.parse(app.dataset.hearthYells || "[]") || []; } catch (e) {}
  const heardYells = new Set(startingYells.map((y) => `${y.key}:${y.raised_at}`));
  const yellRings = initYellRings({ play: playHearthSound });
  hearthDream.setYells(startingYells);
  yellRings.sync(startingYells);
  const applyYells = (yells) => {
    const list = Array.isArray(yells) ? yells : [];
    list.forEach((y) => {
      const id = `${y.key}:${y.raised_at}`;
      if (heardYells.has(id)) return;
      heardYells.add(id);
      if (y.sound && !y.repeat) playHearthSound(y.sound);
    });
    yellRings.sync(list);
    hearthDream?.setYells(list);
  };

  // A tap on the pet (Familiar::Pat): it flashes something fun, its mood eases a
  // little lighter, and a hearth's dream is put away until the next one. Shown
  // here at once; the server picks the face and tells every other screen. The
  // tap that silences a ringing alarm is only that.
  const applyPat = (data) => {
    if (data?.expression) {
      familiarWakeExpr = data.expression;
      familiarHero?.setExpression(data.expression);
    }
    if (data?.flash) familiarHero?.flashExpression?.(data.flash);
    if (data?.dream_dismissed_at) hearthDream?.dismiss(data.dream_dismissed_at);
    armIdleFaceReset();
  };
  app.querySelector(".familiar-char")?.addEventListener("click", async () => {
    if (Date.now() - alarmStoppedAt() < 1000) return;
    if (convoManager.currentConversation()?.mode !== "familiar") return;

    hearthDream?.dismiss(Date.now());
    yellRings.stop();
    try {
      const res = await fetch(app.dataset.familiarPatUrl, {
        method:      "POST",
        credentials: "same-origin",
        headers:     {
          "Content-Type": "application/json",
          Accept:         "application/json",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
        },
        body: JSON.stringify({ conversation_id: currentConversationId }),
      });
      if (res.ok) applyPat(await res.json());
    } catch (_e) { /* a missed tap just doesn't laugh */ }
  });

  // What Familiar is doing in the background (top-right, opposite the timers).
  // Reported by whoever is doing the work - the Mac filling in applications, a
  // worker reading mail - so this only renders and reconciles.
  const familiarProcesses = initFamiliarProcesses({
    container: app.querySelector("[data-familiar-processes]"),
    isFamiliarActiveFn: () => convoManager.currentConversation()?.mode === "familiar",
  });

  // Rituals and reminders: two managers reached from the drawer, each in its
  // own dialog. Fetched when the drawer opens rather than at boot — most
  // sessions never open it, and a stale list would be worse than no list. The
  // counts on the drawer rows come from the same fetch, so opening the drawer
  // is what fills them in.
  //
  // `document`, not `app`: the drawer and the dialogs are SIBLINGS of
  // .familiar-app, not children of it (fixed-position, mounted outside the grid).
  // Scoping the lookup to the app returned null and the panel silently never
  // mounted, no matter how many rituals you had.
  function paintCount(selector) {
    const el = document.querySelector(selector);
    return (n) => {
      if (el) el.textContent = n > 0 ? String(n) : "";
    };
  }

  const rituals = initRituals({
    panel: document.querySelector("[data-familiar-rituals]"),
    list: document.querySelector("[data-familiar-ritual-list]"),
    empty: document.querySelector("[data-familiar-rituals-empty]"),
    indexUrl: "/familiar/rituals",
    onCount: paintCount("[data-familiar-rituals-count]"),
    addBtn: document.querySelector("[data-familiar-add-arcana]"),
    picker: document.querySelector("[data-familiar-arcana-picker]"),
    pickerList: document.querySelector("[data-familiar-arcana-list]"),
    pickerEmpty: document.querySelector("[data-familiar-arcana-empty]"),
    pickerSearch: document.querySelector("[data-familiar-arcana-search]"),
    newBtn: document.querySelector("[data-familiar-add-ritual]"),
    builder: document.querySelector("[data-familiar-builder-modal]"),
    builderForm: document.querySelector("[data-familiar-builder-form]"),
    builderTitle: document.querySelector("[data-familiar-builder-title]"),
    builderAbout: document.querySelector("[data-familiar-builder-about]"),
    builderName: document.querySelector("[data-familiar-builder-name]"),
    builderDesc: document.querySelector("[data-familiar-builder-desc]"),
    builderMade: document.querySelector("[data-familiar-builder-made]"),
    builderSteps: document.querySelector("[data-familiar-builder-steps]"),
    builderNone: document.querySelector("[data-familiar-builder-none]"),
    builderSave: document.querySelector("[data-familiar-builder-save]"),
    builderCancel: document.querySelector("[data-familiar-builder-cancel]"),
    builderError: document.querySelector("[data-familiar-builder-error]"),
    talentPick: document.querySelector("[data-familiar-builder-pick]"),
    talentSearch: document.querySelector("[data-familiar-talent-search]"),
    talentList: document.querySelector("[data-familiar-talent-list]"),
    talentNone: document.querySelector("[data-familiar-talent-none]"),
    talentArgs: document.querySelector("[data-familiar-talent-args]"),
  });
  const familiarReminders = initFamiliarReminders({
    list: document.querySelector("[data-familiar-reminder-list]"),
    empty: document.querySelector("[data-familiar-reminders-empty]"),
    indexUrl: "/familiar/reminders",
    onCount: paintCount("[data-familiar-reminders-count]"),
  });
  document
    .querySelector("[data-familiar-drawer-toggle]")
    ?.addEventListener("click", () => {
      rituals?.refresh();
      familiarReminders?.refresh();
    });

  // Each row opens its dialog and re-fetches: the drawer may have been sitting
  // open a while, and a reminder that fired in the meantime shouldn't still be
  // listed when you finally look.
  function wireManager(openSel, closeSel, modalSel, manager) {
    const modal = document.querySelector(modalSel);
    if (!modal) return;

    // Every opener, not the first — a wall surface has its own settings gear in
    // addition to the drawer link, and both have to open the one dialog.
    document.querySelectorAll(openSel).forEach((opener) => {
      opener.addEventListener("click", () => {
        manager?.refresh();
        if (typeof modal.showModal === "function") modal.showModal();
        else modal.setAttribute("open", "");
      });
    });
    document
      .querySelector(closeSel)
      ?.addEventListener("click", () => modal.close());
  }

  wireManager(
    "[data-familiar-open-rituals]",
    "[data-familiar-rituals-close]",
    "[data-familiar-rituals-modal]",
    rituals,
  );
  wireManager(
    "[data-familiar-open-reminders]",
    "[data-familiar-reminders-close]",
    "[data-familiar-reminders-modal]",
    familiarReminders,
  );
  // Text size reads its value from the DOM, which applyFontScale already keeps
  // current. The other two have to be re-read on open: notification permission
  // is the browser's to change, and it can be revoked in site settings without
  // anything here hearing about it.
  wireManager(
    "[data-familiar-open-settings]",
    "[data-familiar-settings-close]",
    "[data-familiar-settings-modal]",
    {
      refresh: () => {
        refreshNotifyBtn();
        paintMute();
      },
    },
  );

  // The wall-tablet surface. Only mounts when the page rendered it, so this is
  // null everywhere else and every call below is a no-op. It needs
  // renderMarkdown because a receipt bolds the thing it acted on, and the
  // bubble is the only place that text is read here; and it needs the theme
  // table plus `switchTo` because choosing which companion is on the wall is
  // choosing a thread, which repaints the pet through the ordinary switch.
  familiarKiosk = initFamiliarKiosk({
    root: app.querySelector("[data-familiar-kiosk]"),
    conversationIdFn: () => currentConversationId,
    conversationsFn: () => convoManager.conversations,
    themes: familiarThemes,
    // Choosing a companion on the wall re-themes the thread this screen is on,
    // rather than switching threads: a hearth is a single fixed thread, so this is
    // what makes the choice persist on it instead of jumping to a chat thread.
    setTheme: async (theme) => {
      if (!currentConversationId || !theme) return;
      // Paint the pick now so the tap lands on the wall even if the save is slow;
      // the PATCH then persists it (survives a reload) and syncs the other copies
      // of this hearth through the broadcast it sends back.
      const chrome = familiarThemes[theme];
      if (chrome) {
        applyFamiliarTheme({ familiar_theme: theme, familiar_name: chrome.name, familiar_expression: "neutral" });
      }
      const updated = await convoManager.updateConversation(currentConversationId, {
        familiar_theme: theme,
      });
      if (updated) applyFamiliarTheme(updated);
    },
    renderMarkdown,
  });
  familiarKiosk?.sync(messages);

  // The chore hearth. Lives inside the kiosk surface and only mounts when the
  // page rendered its pad, so this is null on the chat and on the ritual
  // kiosk, and every call below is a no-op there.
  //
  // It borrows the kiosk's bubble rather than growing one of its own: a hearth
  // has no thread either, so "what the pet just said" has exactly one home on
  // this screen whichever pad is under it.
  const choreHearth = initChoreHearth({
    root: app.querySelector("[data-familiar-hearth]"),
    app,
    conversationIdFn: () => currentConversationId,
    sayText: (text) => familiarKiosk?.sayText(text),
    // A face, or several in order of preference for the pet showing.
    flashFace: (faces) => {
      const theme = familiarThemes[heroEl?.dataset.familiarTheme];
      familiarHero?.flashExpression?.(drawnFace(theme, [].concat(faces)));
    },
    // Repointing the hearth's groups (here) also re-scopes the rings, sounds and
    // omens, which read the watched set off app.dataset.hearthTags that the chore
    // hearth just rewrote. Keeps every surface on the same groups in one move.
    onTagsChanged: (tags) => {
      hearthRings?.setTags(tags);
      hearthOmen?.setTags(tags);
      hearthDream?.setTags(tags);
    },
    onItems: (items) => {
      hearthDream?.setItems(items);
      hearthOmen?.setItems(items);
    },
    onChoreDreamsChanged: (on) => hearthDream?.setChoreDreams(on),
    onDreamPaceChanged: (pace) => hearthDream?.setPace(pace),
  });

  // The hearth's own chat: the message button swaps the pad for the thread and
  // composer, which a kiosk renders but keeps hidden. Escape or the button puts
  // the pad back.
  const hearthChatToggle = app.querySelector("[data-hearth-chat-toggle]");
  if (hearthChatToggle) {
    const setHearthChat = (open) => {
      app.dataset.hearthChat = open ? "open" : "";
      hearthChatToggle.setAttribute("aria-expanded", String(open));
      if (!open) return;
      scrollToBottom("auto", { force: true });
      input?.focus();
    };
    hearthChatToggle.addEventListener("click", () => setHearthChat(app.dataset.hearthChat !== "open"));
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && app.dataset.hearthChat === "open") setHearthChat(false);
    });
  }

  // Chore broadcasts carry `id: :chores` and the Monitor dispatcher routes by
  // id, so they arrive on their own subscription rather than the familiar one -
  // the same way the timers app takes its own. Resync on connect: a tablet
  // that has been asleep has no idea what the household did while it was out.
  if (choreHearth) {
    Monitor.subscribe("chores", {
      connected() {
        choreHearth.onReconnect();
      },
      received() {
        choreHearth.onChoresChanged();
      },
    });
  }

  // Timer broadcasts carry `id: :timers`, and the Monitor dispatcher routes
  // envelopes by their id — so they arrive on a DEDICATED subscription, not the
  // familiar one above. Mirrors how the Timers app subscribes. Hydrate on (re)connect
  // so a timer set while we were away shows up.
  Monitor.subscribe("timers", {
    connected() {
      familiarTimers?.hydrate();
    },
    received(payload) {
      familiarTimers?.applyBroadcast(payload);
    },
  });

  // Background work rides its own envelope id for the same reason the timers
  // do - the Monitor dispatcher routes by id, not by page. Hydrating on
  // (re)connect is what catches a run that started while the tab was shut.
  Monitor.subscribe("background", {
    connected() {
      familiarProcesses?.hydrate();
    },
    received(payload) {
      familiarProcesses?.applyBroadcast(payload);
    },
  });

  // Familiar's own mute, matching Whisper's control. A row in Settings rather
  // than an icon in the header.
  //
  // The label says whether SOUND is on, not whether mute is - the row is
  // headed "Sound", and a button reading "Mute: off" under it is one negation
  // too many to read at a glance.
  const muteBtn = document.querySelector("[data-familiar-mute]");
  const paintMute = () => {
    if (!muteBtn) return;
    const on = !isFamiliarMuted();
    muteBtn.textContent = on ? "On" : "Off";
    muteBtn.setAttribute("aria-pressed", String(on));
    muteBtn.classList.toggle("on", on);
  };
  // The hearth's corner speaker is the same switch, so each repaints the other.
  const hearthSound = initSoundToggle({
    button: app.querySelector("[data-hearth-sound]"),
    onChange: paintMute,
  });
  muteBtn?.addEventListener("click", () => {
    toggleFamiliarMuted();
    paintMute();
    hearthSound?.paint();
  });
  paintMute();

  // Whether Affirmation is one of the rows in the actions list. A preference
  // rather than a ritual they could delete - see User#familiar_affirmation? for
  // why it cannot be one - so this is where it comes off.
  //
  // Paints the row and the button from the answer the server gives back, not
  // from what was tapped, so a save that failed leaves both saying what is
  // actually stored rather than what was asked for.
  const affirmBtn = document.querySelector("[data-familiar-affirmation]");
  const affirmRow = document.querySelector("[data-familiar-affirmation-row]");
  const paintAffirmation = (on) => {
    if (affirmBtn) {
      affirmBtn.textContent = on ? "On" : "Off";
      affirmBtn.setAttribute("aria-pressed", String(on));
      affirmBtn.classList.toggle("on", on);
    }
    if (affirmRow) affirmRow.hidden = !on;
  };
  affirmBtn?.addEventListener("click", async () => {
    const url = app.dataset.affirmationUrl;
    if (!url) return;

    const next = affirmBtn.getAttribute("aria-pressed") !== "true";
    try {
      const res = await fetch(url, {
        method:      "POST",
        credentials: "same-origin",
        headers:     {
          "Content-Type": "application/json",
          Accept:         "application/json",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
        },
        body: JSON.stringify({ on: next }),
      });
      if (!res.ok) return;

      const data = await res.json().catch(() => null);
      paintAffirmation(data ? data.on === true : next);
    } catch (_e) { /* the row stays as it was, which is what is still stored */ }
  });

  // This surface's "Timer alerts" switch (hearth / kiosk only; the chat never
  // renders the row). Off takes the timer chips away here entirely — the alarm,
  // the face takeover and all — without touching the other surfaces or the
  // chat. Paints from the server's answer, so a failed save leaves the button
  // saying what is actually stored; the live enable/disable rides off the tap
  // so the chips come or go immediately.
  const timerAlertsBtn = document.querySelector("[data-familiar-timer-alerts]");
  const paintTimerAlerts = (on) => {
    if (!timerAlertsBtn) return;
    timerAlertsBtn.textContent = on ? "On" : "Off";
    timerAlertsBtn.setAttribute("aria-pressed", String(on));
    timerAlertsBtn.classList.toggle("on", on);
  };
  timerAlertsBtn?.addEventListener("click", async () => {
    const url = app.dataset.timerAlertsUrl;
    const surface = timerAlertsBtn.dataset.surface;
    if (!url || !surface) return;

    const next = timerAlertsBtn.getAttribute("aria-pressed") !== "true";
    paintTimerAlerts(next);
    familiarTimers?.setEnabled(next);
    try {
      const res = await fetch(url, {
        method:      "POST",
        credentials: "same-origin",
        headers:     {
          "Content-Type": "application/json",
          Accept:         "application/json",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
        },
        body: JSON.stringify({ surface: surface, on: next, conversation_id: app.dataset.timerHearthId || null }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);

      const data = await res.json().catch(() => null);
      const stored = data ? data.on === true : next;
      if (stored !== next) {
        paintTimerAlerts(stored);
        familiarTimers?.setEnabled(stored);
      }
    } catch (_e) {
      // Put both back to what is still stored.
      paintTimerAlerts(!next);
      familiarTimers?.setEnabled(!next);
    }
  });

  // Familiar naps while the realtime channel is down. The hero renders
  // `sleeping` by default (server-side), so a broken/absent JS bundle
  // leaves the familiar honestly asleep instead of fake-awake. Once the Monitor
  // channel connects we wake it to its stored mood; a drop puts it back
  // to sleep. `familiarWakeExpr` tracks the latest real (non-connection)
  // expression so a reconnect restores the right face.
  let familiarWakeExpr = DEFAULT_WAKE_EXPRESSION;

  // Idle face reset: after a couple of minutes of no activity, let Familiar's face
  // settle back to its neutral resting default (a mood shouldn't linger forever
  // with nothing happening). Re-armed on every message, expression change, or
  // interaction; firing also updates familiarWakeExpr so a reconnect doesn't
  // restore the stale mood.
  //
  // Mirrors FamiliarExpressionResetWorker::IDLE_AFTER, which is the authoritative
  // one — it writes the column and broadcasts, and this only paints. Keeping
  // the two the same means a tablet with a live socket and one that lost it
  // rest at the same moment instead of minutes apart.
  const IDLE_FACE_MS = 2 * 60 * 1000;
  let idleFaceTimer = 0;
  const armIdleFaceReset = () => {
    if (idleFaceTimer) clearTimeout(idleFaceTimer);
    idleFaceTimer = window.setTimeout(() => {
      familiarWakeExpr = "neutral";
      familiarHero?.setExpression("neutral");
    }, IDLE_FACE_MS);
  };

  const familiarWake = () => {
    // Don't wake the face while Familiar is still usage-capped — a channel
    // reconnect shouldn't flip the pet from sleeping back to its mood when
    // it's actually still asleep. (usageCapped is defined below; resolved at
    // call time.)
    if (usageCapped()) {
      familiarSleep();
      return;
    }
    // Put the remembered mood back underneath, then lift the sleep state — the
    // pet falls to its mood, or to any OTHER state still standing (a spell's
    // mood, an open gate).
    familiarHero?.setExpression(familiarWakeExpr);
    familiarHero?.releaseExpression?.("sleep");
    armIdleFaceReset();
  };
  // Asleep is a HELD STATE, not a transient: it stays until the familiar wakes, and at
  // sleep strength nothing shows over it — no standing face, whatever a spell
  // raised it with, and no passing one (thinking, a flash) — so a turn that
  // fails (Mac unreachable) doesn't leave the familiar stuck mid-thought. The stored
  // mood lives in familiarWakeExpr and under the hold, restored on wake.
  const familiarSleep = () =>
    familiarHero?.holdExpression?.("sleep", "sleeping", FACE_STRENGTH.sleep);
  armIdleFaceReset(); // start the idle clock on load

  // ---------- sleeping chip + queue-while-asleep ----------
  //
  // Two ways Familiar is "asleep": a server usage-cap (familiar_sleep broadcast /
  // bootstrap, carries a wake time) or the realtime channel being down
  // (channelConnected=false, no wake time). Either raises a persistent chip
  // above the composer and holds new Familiar sends in the queue with a cancel
  // ✕, until the familiar wakes. (channelConnected / sleepUntil / sleepWake are
  // declared in the early-state block above to avoid a TDZ.)
  const usageCapped = () =>
    sleepUntil != null && new Date(sleepUntil).getTime() > Date.now();
  const onFamiliarConversation = () =>
    (convoManager.currentConversation()?.mode || app.dataset.activeMode) ===
    "familiar";
  // Familiar can't hear you when the channel is down OR it's usage-capped.
  const familiarAsleep = () => !channelConnected || usageCapped();

  function updateSleepChip() {
    if (!sleepChip) return;
    // The chip is a Familiar concept; never show it on claude/bash/speak.
    const show = onFamiliarConversation() && familiarAsleep();
    sleepChip.hidden = !show;
    if (!show) return;
    const who = familiarName();
    // Three states, and they must not read alike. "reconnecting" is the benign
    // one — the socket dropped, it'll come back on its own, nothing is wrong.
    // An OUTAGE is not that: it will not fix itself, and saying "reconnecting"
    // there is the app telling you to wait for something that isn't coming.
    //
    // Said in character, though. This is the pet on the person's home screen,
    // not a status page — "messages aren't going through" is true and reads
    // like a 500. They're worn out, and they'll be back.
    if (sleepReason === "gpt_outage") {
      sleepText.textContent = `${who}'s crashed out. Check back in a bit?`;
    } else if (usageCapped()) {
      sleepText.textContent = sleepWake
        ? `${who}'s asleep until ${sleepWake}`
        : `${who}'s asleep`;
    } else {
      sleepText.textContent = `${who}'s asleep — reconnecting…`;
    }
  }

  // Dress the page for the thread we actually opened into. Deliberately down
  // here rather than beside the hydrate up top: this reaches the hero, the
  // timer chips, `familiarWakeExpr` and the sleep chip, none of which exist yet at
  // that point, and a `let` read before its declaration throws. Nothing paints
  // between the two - init is one synchronous run - so late costs nothing.
  syncConversationChrome();

  function clearLocalState() {
    clearAllPersisted();
    clearQueue();
    messages = [];
    Array.from(
      thread.querySelectorAll("[data-message-id], [data-local-id]"),
    ).forEach((n) => n.remove());
    unreadCount = 0;
    updateJumpBtn();
    refetchHistory();
    scrollToBottom("auto");
  }

  // Slash autocomplete has to bind BEFORE the composer's Enter-to-send
  // listener so it can `stopImmediatePropagation` when it consumes Enter
  // to complete a command (otherwise the completed verb gets sent as a
  // message before the user has typed the args).
  setupSlashAutocomplete({
    input,
    popover: app.querySelector("[data-familiar-slash-popover]"),
    autosize: () => autosize(),
    // Read for the live mode + owner flag, so the offered commands narrow to
    // whatever the thread on screen can actually do.
    app,
  });

  // Composer image attachments — file picker, paste, and drag-drop. Uploads
  // each image to /familiar/uploads and holds the signed id; handleSend pulls the
  // ready ones out via commit(). Notices (bad type, too big, upload failure)
  // surface as a local system bubble.
  const composerAttachments = initComposerAttachments({
    composer,
    input,
    thread,
    tray: app.querySelector("[data-familiar-attach-tray]"),
    fileInput: app.querySelector("[data-familiar-file]"),
    attachBtn: app.querySelector("[data-familiar-attach]"),
    onNotice: (msg) => surfaceLocal(msg),
  });

  // ---- replying to one message rather than to the thread ----
  //
  // One target at a time. Picking another replaces it, sending clears it, the ✕
  // cancels, and switching threads drops it — a quote is only meaningful next
  // to the conversation it came out of.
  function setReplyTarget(target) {
    replyTarget = target || null;
    if (!replyBar) return;
    replyBar.hidden = !replyTarget;
    if (!replyTarget) return;
    // `peer` over `author` when both are there: a reply to something relayed
    // goes to the PERSON, and the bar is the last chance to notice that before
    // the words leave the house.
    const who = replyTarget.peer || replyTarget.author || "";
    replyLabel.textContent = [who, replyTarget.excerpt]
      .filter(Boolean)
      .join(": ");
    input?.focus();
  }

  app
    .querySelector("[data-familiar-reply-clear]")
    ?.addEventListener("click", () => setReplyTarget(null));

  // Tapping the quoted stub jumps to what it quotes, and flashes it — a reply
  // three screens down from its subject is the whole reason the quote is there.
  // The raw notes behind a voice-notes summary, line by line with the time
  // each was said.
  const notesModal = document.querySelector("[data-familiar-notes-modal]");
  const notesList = notesModal?.querySelector("[data-familiar-notes-lines]");
  const notesAudio = notesModal?.querySelector("[data-familiar-notes-audio]");
  // The recording's pieces, in order, and the one loaded in the player.
  let notesPieces = [];
  let notesPiece = -1;
  notesModal
    ?.querySelector("[data-familiar-notes-close]")
    ?.addEventListener("click", () => notesModal.close());
  notesModal?.addEventListener("close", () => notesAudio?.pause());

  // Plays piece `index` from `offset` seconds in, and the pieces after it on
  // from there, so the recording plays through as one.
  const playPiece = (index, offset = 0) => {
    const piece = notesPieces[index];
    if (!piece || !notesAudio) return;

    notesPiece = index;
    const seek = () => {
      notesAudio.currentTime = Math.max(0, offset);
      notesAudio.play().catch(() => {});
    };
    if (notesAudio.dataset.src === piece.url) return seek();

    notesAudio.dataset.src = piece.url;
    notesAudio.src = piece.url;
    notesAudio.addEventListener("loadedmetadata", seek, { once: true });
    notesAudio.load();
  };
  notesAudio?.addEventListener("ended", () => playPiece(notesPiece + 1));

  // The piece holding the moment `iso`, and how far into it, or null. A
  // couple of seconds early, so a line is heard from its start.
  const pieceAt = (iso) => {
    const at = Date.parse(iso || "");
    if (!at) return null;

    for (let index = notesPieces.length - 1; index >= 0; index--) {
      const start = Date.parse(notesPieces[index].started_at);
      const end = start + (notesPieces[index].duration + 2) * 1000;
      if (at >= start - 2000 && at <= end) return { index, offset: (at - start) / 1000 - 2 };
    }
    return null;
  };
  // The dialog has no padding of its own, so a click landing on it rather
  // than inside it is on the backdrop.
  notesModal?.addEventListener("click", (e) => {
    if (e.target === notesModal) notesModal.close();
  });
  // One line of notes: when it was said, which plays the recording from there,
  // and who said which part when that's known.
  const notesRow = (line) => {
    const row = document.createElement("li");
    const moment = pieceAt(line.said_at);
    const at = document.createElement(moment ? "button" : "span");
    at.className = "familiar-notes-at";
    at.textContent = line.at || "";
    if (moment) {
      at.type = "button";
      at.addEventListener("click", () => playPiece(moment.index, moment.offset));
    }
    const text = document.createElement("span");
    const parts = (
      line.runs?.length ? line.runs : [{ speaker: line.speaker || null, text: line.text }]
    );
    parts.forEach((part, index) => {
      if (index) text.append(" ");
      if (part.speaker) {
        const who = document.createElement("b");
        who.className = "familiar-notes-speaker";
        who.textContent = `${part.speaker}: `;
        text.append(who);
      }
      text.append(part.text || "");
    });
    row.classList.toggle("familiar-notes-removed", !!line.removed);
    row.append(at, text);
    return row;
  };
  thread.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-notes-open]");
    if (!btn?.dataset.notesId || !notesModal) return;

    btn.disabled = true;
    fetch(`/familiar/voice_notes/${btn.dataset.notesId}`, {
      credentials: "same-origin",
      headers: { Accept: "application/json" },
    })
      .then((response) => {
        if (!response.ok) throw new Error(`raw notes: ${response.status}`);
        return response.json();
      })
      .then(({ lines, recording, audio }) => {
        notesPieces = audio || [];
        notesPiece = -1;
        if (notesAudio) {
          notesAudio.hidden = !notesPieces.length;
          notesAudio.removeAttribute("src");
          delete notesAudio.dataset.src;
        }
        const heading = (label) => {
          const row = document.createElement("li");
          row.className = "familiar-notes-heading";
          row.textContent = label;
          return row;
        };
        // The Mini's reading of the whole recording, when there is one, goes
        // first: it's the complete record. The lines heard live follow.
        const fromRecording = recording?.lines || [];
        const rows = [];
        if (fromRecording.length) {
          rows.push(heading("Recording"), ...fromRecording.map(notesRow));
          if ((lines || []).length) rows.push(heading("Heard live"));
        } else if (recording?.status === "waiting") {
          rows.push(heading("Reading the recording…"));
        }
        rows.push(...(lines || []).map(notesRow));
        notesList.replaceChildren(...rows);
        if (typeof notesModal.showModal === "function") notesModal.showModal();
        else notesModal.setAttribute("open", "");
      })
      .catch(() => {
        btn.textContent = "Couldn't load notes";
        setTimeout(() => { btn.textContent = "Raw notes"; }, 2600);
      })
      .finally(() => { btn.disabled = false; });
  });

  thread.addEventListener("click", (e) => {
    const stub = e.target.closest("[data-quote]");
    if (!stub) return;
    const target = thread.querySelector(selectorForId(stub.dataset.quoteId));
    if (!target) return;
    target.scrollIntoView({ behavior: "smooth", block: "center" });
    target.classList.add("familiar-msg-flash");
    setTimeout(() => target.classList.remove("familiar-msg-flash"), 1400);
  });

  // Long-press / right-click a message bubble → Reply / Copy ID / Copy full
  // message / Report a problem.
  initMessageContextMenu(thread, app, {
    onNotice: (msg) => surfaceLocal(msg),
    onReply: (target) => setReplyTarget(target),
  });

  composer.addEventListener("submit", (e) => {
    e.preventDefault();
    handleSend(input.value);
  });

  // iOS reliability: tapping Send while the textarea is focused would first
  // blur the input — the keyboard retracts, the composer shifts down, and the
  // button slides out from under the finger, so the click never lands and the
  // message (often a slash command, since that's when the popover adds height)
  // silently doesn't send. Preventing the button's pointerdown default keeps
  // the input focused: the tap reliably submits and the keyboard stays up for
  // rapid sends. The click→submit still fires (only focus-steal is cancelled).
  const sendBtn = composer.querySelector("[data-familiar-send]");
  sendBtn?.addEventListener("pointerdown", (e) => e.preventDefault());

  // Hands-free: the 💬 at the left of a Familiar thread's composer opens the mic
  // and leaves it open. Only in a Familiar thread; the other modes' avatars are
  // just marks.
  const voicePanel = app.querySelector("[data-familiar-voice]");
  const composerAvatar = composer.querySelector("[data-familiar-composer-avatar]");
  if (voicePanel && composerAvatar) {
    voice = initVoice({
      composer,
      input,
      avatar: composerAvatar,
      panel: voicePanel,
      prefs: bootstrap.voice,
      conversation: () => convoManager.currentConversation(),
      send: (body, metadata) => new Promise((resolve, reject) => {
        sendMessageTo(currentConversationId, body, null, null, {
          metadata,
          onSent: resolve,
          onFailed: reject,
        });
      }),
      withdraw: (id) => fetch(`${sendUrl}/${id}/withdraw`, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          Accept: "application/json",
          "X-CSRF-Token":
            document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
        },
      }).then((response) => response.json()),
      notes: {
        // One line as kept by voice/unsent.js, which says which thread it
        // was said in.
        add: (entry) =>
          voiceNotes("add", {
            ...entry,
            conversation_id: entry.conversation_id ?? currentConversationId,
          }),
        undo: (session) => voiceNotes("undo", { session }),
        finish: (session) => voiceNotes("finish", { session }),
      },
    });
    composerAvatar.addEventListener("click", () => {
      if (composer.dataset.mode === "familiar") voice.toggle();
    });
  }
  // Notes taken out loud (Familiar::VoiceNotes). Rejects on a failed save, so
  // the session can say so.
  function voiceNotes(verb, body) {
    return fetch(`/familiar/voice_notes/${verb}`, {
      method: "POST",
      credentials: "same-origin",
      headers: {
        Accept: "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token":
          document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "",
      },
      body: JSON.stringify(body),
    }).then((response) => {
      if (!response.ok) {
        const error = new Error(`voice notes ${verb}: ${response.status}`);
        error.status = response.status;
        throw error;
      }
      return response.json();
    });
  }

  // The hearth's mic: one message to the main Familiar thread of whoever is here,
  // its reply in the pet's speech bubble (see the realtime handler).
  const hearthMic = app.querySelector("[data-hearth-mic]");
  const hearthVoicePanel = app.querySelector("[data-hearth-voice]");
  const hearthVoiceTo = Number(hearthMic?.dataset.conversationId) || null;
  if (hearthMic && hearthVoicePanel && hearthVoiceTo) {
    hearthVoice = initVoice({
      composer: hearthMic,
      input,
      avatar: hearthMic,
      panel: hearthVoicePanel,
      prefs: bootstrap.voice,
      once: true,
      conversation: () => ({ familiar_name: hearthMic.dataset.familiarName, mode: "familiar", metadata: {} }),
      send: (body, metadata) => new Promise((resolve, reject) => {
        sendMessageTo(hearthVoiceTo, body, null, null, {
          metadata,
          onSent: (message) => {
            if (message?.id != null) hearthVoiceSent.add(Number(message.id));
            resolve(message);
          },
          onFailed: reject,
        });
      }),
      // Nothing is ever taken back: a one-shot stops listening once it sends.
      withdraw: () => Promise.resolve({ withdrawn: false }),
    });
    hearthMic.addEventListener("click", () => hearthVoice.toggle());
  }

  initVoiceSettings(document.querySelector("[data-familiar-voice-settings]"), {
    onSaved: (prefs) => voice?.setPrefs(prefs),
  });

  // Two-part Enter → send. Historically the single keydown handler used
  // `!e.isComposing` as an IME guard, but iOS's predictive-text state
  // marks compositions inconsistently — sometimes an Enter press comes
  // through with isComposing:true and our handler no-ops, letting the
  // textarea insert a newline instead of sending. Result: intermittent
  // "sometimes it sends, sometimes it makes a new line" experience.
  //
  // Fix: keep the keydown handler (fast path for physical keyboards
  // where Shift+Enter should insert a newline), AND add a `beforeinput`
  // backstop that catches the iOS software-keyboard case where keydown
  // Enter didn't reach us. `insertLineBreak` is fired reliably on all
  // platforms for the "user pressed the Return key" intent — intercept
  // that and submit instead.
  // Consistent Enter behavior across devices, WITH newline support:
  //
  //   Desktop keyboard:
  //     Enter        → submit
  //     Shift+Enter  → newline (default browser behavior; we don't touch it)
  //
  //   Mobile / iOS software keyboard:
  //     Return       → newline (no forced-submit hijack; textarea default)
  //     Send button  → submit (tap the .familiar-send button in the composer)
  //
  // Previous version forcibly submitted on `insertLineBreak` beforeinput,
  // which blocked all newline insertion on iOS (where that event fires for
  // every Return press). Removed. Physical keyboards still get the fast
  // Enter=submit path via keydown; mobile users tap the Send button.
  // Enter-to-send is a terminal (bash) affordance only — it's a REPL, so
  // Return runs the command. Every other mode (claude, speak, familiar) treats
  // Return as a newline and sends via the Send button; Shift+Enter is always
  // a newline. Keyed off mode, not device, so it's consistent across desktop
  // and the mobile PWA. `composer.dataset.mode` is kept current on every
  // conversation switch (conversations.js) for the avatar/CSS, so it's a
  // reliable live source here too.
  // Enter-to-send. Bash (a REPL) submits on Enter in every environment.
  // Otherwise:
  //   * Desktop (a fine pointer ≈ a physical keyboard): Enter submits,
  //     Shift+Enter inserts a newline.
  //   * Mobile / touch: Enter is ALWAYS a newline — users send via the Send
  //     button — so we never hijack it and the software keyboard / its return
  //     key (enterkeyhint) are left exactly as they were.
  // `(pointer: fine)` is the desktop signal, read live so it tracks the
  // environment (e.g. an iPad that gains a trackpad keyboard). isComposing
  // guards IME / predictive-text Enters.
  input.addEventListener("keydown", (e) => {
    if (e.key !== "Enter" || e.shiftKey || e.isComposing) return;
    // The `:name` icon picker is open and Enter belongs to IT — that's how you
    // choose the highlighted one. Without this the same keypress also sent the
    // message, half-written, every single time.
    if (autocompleteOpenFor(input) || e.defaultPrevented) return;
    if (composer.dataset.mode === "bash" || hasKeyboard()) {
      e.preventDefault();
      handleSend(input.value);
    }
  });

  // Type-anywhere: if the composer ISN'T focused and the person starts typing a
  // real character (no ctrl/meta/alt, not Enter/arrows/etc.), route it into the
  // composer and focus — so keystrokes land where they expect instead of
  // vanishing. Ignored while another field/editable is focused.
  const isEditableTarget = (el) =>
    el &&
    (el.tagName === "INPUT" ||
      el.tagName === "TEXTAREA" ||
      el.tagName === "SELECT" ||
      el.isContentEditable);
  document.addEventListener("keydown", (e) => {
    if (e.defaultPrevented) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (e.key == null || e.key.length !== 1) return; // printable single chars only
    if (document.activeElement === input) return;
    if (isEditableTarget(document.activeElement)) return;
    // The composer is behind the questions screen while that's open.
    if (document.querySelector("[data-familiar-waiting]:not([hidden])")) return;
    e.preventDefault();
    input.value += e.key;
    input.focus();
    autosize();
  });

  // Click-to-focus (mouse only — a mobile TAP shouldn't pop the keyboard
  // unexpectedly). A plain click anywhere in the thread, on a message or
  // between them, puts the cursor in the composer. What isn't a plain click is
  // left alone: a drag or a hold (selecting, scrolling), a double-click or a
  // Shift-click (selecting words), and a click on anything that does something
  // of its own.
  //
  // `select` is among those for the same reason every other control is: the
  // composer taking focus closed its popup in the frame it opened, so a "Who did
  // it?" could be opened and never picked from.
  //
  // Pictures are among them because a click opens the viewer.
  const ACTS_ON_CLICK =
    "a, button, input, select, textarea, label, summary, img, video, audio, " +
    "[role='button'], [contenteditable], [tabindex]";
  // How long a press can last and still be a click.
  const CLICK_HOLD_MS = 500;
  let press = null;
  thread.addEventListener("pointerdown", (e) => {
    press = { x: e.clientX, y: e.clientY, at: performance.now() };
  });
  const plainClick = (e) => {
    if (!press || e.detail > 1) return false;
    if (e.shiftKey || e.metaKey || e.ctrlKey || e.altKey) return false;
    const moved = Math.hypot(e.clientX - press.x, e.clientY - press.y);
    return moved <= TAP_SLOP_PX && performance.now() - press.at <= CLICK_HOLD_MS;
  };
  thread.addEventListener("click", (e) => {
    // By what made the click where the browser says: an iPad with a trackpad
    // matches `pointer: fine`, and a finger on its screen is still a tap.
    if (!(e.pointerType ? e.pointerType === "mouse" : hasKeyboard())) return;
    if (e.defaultPrevented || !plainClick(e) || e.target.closest(ACTS_ON_CLICK)) return;
    // Something the click opened has a field of its own.
    const holder = document.activeElement;
    if (![document.body, input].includes(holder) || document.querySelector("dialog[open]")) return;
    const sel = window.getSelection && window.getSelection();
    if (sel && sel.toString().length > 0) return; // don't steal focus mid-selection
    // Focus as a convenience, not because they asked to type. Marked BEFORE the
    // call, since the focus handler and the hero's resize both read it.
    focusedIncidentally = true;
    input.focus({ preventScroll: true });
  });

  // Reaching for the composer itself — or leaving it — settles the question.
  input.addEventListener("pointerdown", () => {
    focusedIncidentally = false;
  });
  input.addEventListener("blur", () => {
    focusedIncidentally = false;
  });

  // The Familiar hero grows/shrinks over a 220ms CSS transition when the
  // composer gains/loses focus (the mobile keyboard opening/closing). That
  // resizes the thread AFTER any immediate scrollToBottom already ran,
  // stranding the newest message off-screen. Re-pin to the bottom when the
  // transition settles, and directly on focus/blur.
  const repinIfAtBottom = () => {
    if (atBottom || pinningToCompose()) scrollToBottom("auto");
  };
  heroEl?.addEventListener("transitionend", (e) => {
    if (e.propertyName === "min-height" || e.propertyName === "max-height")
      repinIfAtBottom();
  });
  // Reaching for the composer does NOT take them anywhere. They are often
  // typing FROM something further up - answering it, or copying pieces of
  // several messages into one reply - and moving the thread out from under
  // that is the whole complaint.
  //
  // What the window is for is the reader who was ALREADY at the bottom: on
  // mobile the keyboard shoves the viewport around for a few hundred
  // milliseconds after focus, `atBottom` reads false partway through it, and
  // without the pin they end up a message or two above the newest one having
  // asked for nothing. It holds a position; it never travels to one.
  input.addEventListener("focus", () => {
    armIdleFaceReset(); // interacting with the composer is activity
    if (!composerFocused() || !measureAtBottom()) return;

    composePinUntil = Date.now() + COMPOSE_PIN_MS;
    scrollToBottom("auto");
  });
  input.addEventListener("blur", repinIfAtBottom);

  function autosize() {
    input.style.height = "auto";
    input.style.height =
      Math.min(input.scrollHeight, window.innerHeight * 0.3) + "px";
  }
  input.addEventListener("input", autosize);
  autosize();

  // Height source of truth: `window.innerHeight`. This is the ONE
  // measurement that iOS Safari standalone PWA reports accurately in
  // every keyboard / URL-bar state. `100dvh`, `visualViewport.height`,
  // and `position: fixed; bottom: 0` have all misbehaved on user's
  // device (composer floating mid-screen with few messages, disappearing
  // off-bottom with many messages, pushed below the keyboard on focus).
  //
  // Pump into `--familiar-app-h`, then let CSS bind `.familiar-app` height to it.
  // Clear any lingering `--familiar-vv-height` from earlier bundles.
  document.documentElement.style.removeProperty("--familiar-vv-height");

  // Bigger than any URL bar, smaller than any keyboard. See setAppHeight.
  const STALE_VIEWPORT_GAP = 160;

  // ---- reader font size ----
  //
  // One multiplier, bound to every pixel font size. The server renders the saved
  // value inline so the first paint is already right; this is for changes made
  // after that, from the stepper or from Familiar.
  const FONT_MIN = 60;
  const FONT_MAX = 200;
  const FONT_STEP = 10;

  function applyFontScale(scale) {
    const pct = Math.min(FONT_MAX, Math.max(FONT_MIN, Number(scale) || 100));
    // On the root as well as the app: the drawer, modals and notices sit
    // beside `.familiar-app`, and every pixel font size reads this (TextSizeCss).
    [document.documentElement, app].forEach((el) =>
      el.style.setProperty("--familiar-font-scale", String(pct / 100)),
    );
    app.dataset.fontScale = String(pct);
    const out = document.querySelector("[data-familiar-font-value]");
    if (out) out.textContent = `${pct}%`;
    // The bubbles just changed height, so whoever was reading the newest
    // message should still be looking at it.
    if (atBottom) scrollToBottom("auto");
    return pct;
  }

  async function nudgeFontScale(delta) {
    const url = app.dataset.fontScaleUrl;
    if (!url) return;

    const next = applyFontScale(Number(app.dataset.fontScale || 100) + delta);
    try {
      await fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/json",
          "X-CSRF-Token":
            document
              .querySelector('meta[name="csrf-token"]')
              ?.getAttribute("content") || "",
        },
        body: JSON.stringify({ scale: next }),
      });
    } catch (_e) {
      // Optimistic on purpose: the size already changed on screen, and a failed
      // save costs them one tap next time rather than a snap-back mid-read.
    }
  }

  applyFontScale(app.dataset.fontScale || 100);
  document
    .querySelector("[data-familiar-font-smaller]")
    ?.addEventListener("click", () => nudgeFontScale(-FONT_STEP));
  document
    .querySelector("[data-familiar-font-bigger]")
    ?.addEventListener("click", () => nudgeFontScale(FONT_STEP));

  // How big the pet is drawn. Same shape as the text size above, and the same
  // reason for living on the server rather than in localStorage — but this one
  // also decides how tall the hero band is, because the band is sized to the
  // character (see .familiar-char). Shrinking the pet is how you get more
  // thread, which is the point of offering it.
  const PET_MIN = 60;
  const PET_MAX = 160;
  const PET_STEP = 10;

  function applyPetScale(scale) {
    const pct = Math.min(PET_MAX, Math.max(PET_MIN, Number(scale) || 100));
    app.style.setProperty("--familiar-pet-scale", String(pct / 100));
    app.dataset.petScale = String(pct);
    const out = document.querySelector("[data-familiar-pet-value]");
    if (out) out.textContent = `${pct}%`;
    // The thread just got taller or shorter under them.
    if (atBottom) scrollToBottom("auto");
    return pct;
  }

  async function nudgePetScale(delta) {
    const url = app.dataset.petScaleUrl;
    if (!url) return;

    const next = applyPetScale(Number(app.dataset.petScale || 100) + delta);
    try {
      await fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/json",
          "X-CSRF-Token":
            document
              .querySelector('meta[name="csrf-token"]')
              ?.getAttribute("content") || "",
        },
        body: JSON.stringify({ scale: next }),
      });
    } catch (_e) {
      // Optimistic, as above: it already moved on screen, and a failed save
      // costs one tap next time rather than snapping back under them.
    }
  }

  applyPetScale(app.dataset.petScale || 100);
  document
    .querySelector("[data-familiar-pet-smaller]")
    ?.addEventListener("click", () => nudgePetScale(-PET_STEP));
  document
    .querySelector("[data-familiar-pet-bigger]")
    ?.addEventListener("click", () => nudgePetScale(PET_STEP));

  // Any focused editable, not just the composer — a form field inside a
  // message opens the keyboard too, and treating that as "no keyboard" would
  // fight the real one.
  const typingSomewhere = () => {
    const el = document.activeElement;
    if (!el || el === document.body) return false;

    return (
      el.isContentEditable ||
      ["INPUT", "TEXTAREA", "SELECT"].includes(el.tagName)
    );
  };

  let rafH = 0;
  const setAppHeight = () => {
    if (rafH) return;
    rafH = requestAnimationFrame(() => {
      rafH = 0;
      const wh = window.innerHeight;
      const vvh = window.visualViewport
        ? Math.round(window.visualViewport.height)
        : null;
      // Prefer visualViewport.height when available — it always matches
      // the visible viewport (excludes keyboard). window.innerHeight can
      // report the LAYOUT viewport on some iOS PWA configurations,
      // which is bigger than what's visible when the keyboard is up.
      // ...but a keyboard that closed while the app was BACKGROUNDED never
      // fires a resize, so on resume visualViewport can still be reporting the
      // keyboard-sized viewport. That left the composer stranded mid-screen
      // with no keyboard under it and nothing to nudge it back.
      //
      // Nothing focused means no keyboard, so a viewport that's dramatically
      // shorter than the window is a stale reading and the window wins. The
      // threshold is well past any URL bar (~100px) and well under any
      // keyboard (~300px), so this only ever fires on the stale case.
      const stale =
        vvh != null && !typingSomewhere() && wh - vvh > STALE_VIEWPORT_GAP;
      const h = (stale ? wh : vvh) || wh;
      document.documentElement.style.setProperty("--familiar-app-h", `${h}px`);
      // Debug: publish to the drawer footer so misreports are visible.
      const setV = (sel, val) => {
        const el = document.querySelector(sel);
        if (el) el.textContent = val;
      };
      setV("[data-familiar-version-apph]", `${h}`);
      setV("[data-familiar-version-vvh]", vvh != null ? `${vvh}` : "n/a");
      setV("[data-familiar-version-winh]", `${wh}`);

      // The thread's height is bound to --familiar-app-h, so this resize just
      // shrank/grew the scroll viewport (keyboard opening/closing, URL bar,
      // rotation). If we were pinned to the bottom, re-pin — otherwise the
      // keyboard opening leaves you scrolled a couple messages up from the
      // newest one. iOS fires these visualViewport events repeatedly across
      // the keyboard animation, so each one re-pins and the bottom tracks
      // the shrink smoothly. Gated on atBottom so a scrolled-up reader is
      // left where they are — EXCEPT through the keyboard arriving, where we
      // force the pin so the shrinking viewport can't strand the thread above
      // it (the bug: keyboard covering the messages / long message below view).
      if (atBottom || pinningToCompose()) scrollToBottom("auto");
    });
  };
  setAppHeight();
  window.addEventListener("resize", setAppHeight);
  window.addEventListener("orientationchange", setAppHeight);
  window.visualViewport?.addEventListener("resize", setAppHeight);
  // Also re-measure on scroll and focus/blur — iOS fires visualViewport
  // scroll BEFORE resize in some keyboard transitions.
  window.visualViewport?.addEventListener("scroll", setAppHeight);
  window.addEventListener("focusin", setAppHeight);
  window.addEventListener("focusout", setAppHeight);

  // Coming back from the background. iOS suspends the page, so a keyboard
  // dismissed while away produces no event at all — without this the app
  // repaints at whatever height it was frozen at. Measured several times
  // because the first reading after a resume is often still the old one, and
  // the viewport settles over a few hundred milliseconds.
  const remeasureAfterResume = () => {
    setAppHeight();
    [60, 250, 600].forEach((ms) => setTimeout(setAppHeight, ms));
  };
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) remeasureAfterResume();
  });
  window.addEventListener("pageshow", remeasureAfterResume);

  // Layout-viewport-scroll compensator (unchanged) — no height side-effect.
  if (window.visualViewport) {
    const vv = window.visualViewport;
    let rafId = 0;
    const applyTop = () => {
      if (rafId) return;
      rafId = requestAnimationFrame(() => {
        rafId = 0;
        if (vv.offsetTop > 0) {
          document.documentElement.style.setProperty(
            "--familiar-vv-top",
            `${vv.offsetTop}px`,
          );
        } else {
          document.documentElement.style.removeProperty("--familiar-vv-top");
        }
      });
    };
    vv.addEventListener("resize", applyTop, { passive: true });
    vv.addEventListener("scroll", applyTop, { passive: true });
    applyTop();
  }

  // ---------- realtime + drain triggers ----------

  // `label` names a state drawn without words, so it can still be read out
  // and hovered.
  function setStatus(text, cls, label = text) {
    if (!status) return;
    status.textContent = text;
    status.className = "familiar-status" + (cls ? ` ${cls}` : "");
    status.title = label;
    status.setAttribute("aria-label", label);
  }

  function drainHooks() {
    return {
      onSending: (e) => {
        if (e.conversation_id === currentConversationId)
          markQueuedSending(e.local_id);
      },
      onSent: (e, message) => {
        message = adoptSendResponse(e, message);
        const targetConv = e.conversation_id || currentConversationId;
        if (targetConv === currentConversationId) {
          messages = upsertPersisted(currentConversationId, messages, message);
          upsertMessage(message, { live: true });
        } else {
          upsertPersisted(targetConv, loadMessages(targetConv), message);
        }
        convoManager.bumpActivity(targetConv, message.created_at);
      },
      onPermanentFail: (e, reason) => {
        if (e.conversation_id === currentConversationId)
          markQueuedFailed(e.local_id, reason);
      },
    };
  }

  function scheduleDrain() {
    if (!navigator.onLine) return;
    drainQueue(drainHooks());
  }

  let hasBeenConnected = false;
  let wasDisconnected = false;

  // The socket notices a dead network only on its next stale-ping check, so a
  // lost network marks the page down at once. Only `connected()` marks it up
  // again: being back online is not the same as the channel being back.
  // Opened with no signal at all (the app or home-screen app booting from its
  // cached copy), the channel never connects, so nothing above ever puts Familiar
  // to sleep: do it here, so what shows is a sleeping Familiar that still takes
  // messages into the queue.
  const sleepWhileOffline = () => {
    app.dataset.connection = "down";
    if (!hassUp()) familiarSleep();
    updateSleepChip();
  };

  // A Hearth tablet still reaching Home Assistant on the home network runs its
  // spell buttons and enchantments without the server, and its presses queue
  // until it's back. So Familiar stays awake and the pad keeps its color; only
  // the pill says the server is gone. `data-hass` is only ever set inside the
  // Hearth app, which is the only place these events come from.
  const hassUp = () => app.dataset.hass === "up";
  onApp("hass-connection", (detail) => {
    app.dataset.hass = detail?.connected === false ? "down" : "up";
    if (channelConnected) return;
    if (hassUp()) familiarWake();
    else familiarSleep();
  });
  if (hassConnected()) {
    app.dataset.hass = "up";
    familiarWake();
  }

  window.addEventListener("offline", sleepWhileOffline);
  if (!navigator.onLine) sleepWhileOffline();

  Monitor.subscribe(monitorChannel, {
    connected() {
      // A dot rather than a word: being connected is the normal state.
      setStatus("", "connected", "Connected");
      app.dataset.connection = "up";
      channelConnected = true;
      familiarWake();
      updateSleepChip();
      // Reconnected: drain anything held while the channel was down.
      scheduleDrain();
      refetchHistory();
      // UNCONDITIONAL, exactly like `refetchHistory` above it, and that symmetry
      // is the fix rather than a tidy-up.
      //
      // It sat behind `hasBeenConnected && wasDisconnected`, which needs
      // `disconnected()` to have RUN. An iOS PWA coming back from the
      // background doesn't give it that: the page is frozen, so no callback
      // fires while the socket dies, and the monitor notices a stale connection
      // on resume and goes straight to `connected()` with `wasDisconnected`
      // still false. History refetched, the strip did not.
      //
      // Which is precisely what 5 Oct looked like. The laundry gate opened at
      // 9:00:37am with the app backgrounded; resuming it brought the bubble
      // back saying the gate was open and left the strip empty, and a force
      // quit fixed it - because a cold load reads `bootstrap.omens` and never
      // touches this path at all.
      //
      // The `visibilitychange` call is not a second net for this. It fires at
      // the worst moment for a request - the network stack may not be back, and
      // `refetchOmens` swallows a failure and never retries - so the reconnect
      // is the one that happens with the socket proven up.
      //
      // Cost on a first connect: one GET immediately after bootstrap asked the
      // same question. `refetchHistory` has always paid it.
      refetchOmens();
      waiting.refresh();
      reloadIfDeployed();
      convoManager.refresh().catch(() => {});
      if (hasBeenConnected && wasDisconnected) {
        requestShellRefresh();
        checkForServiceWorkerUpdate();
      }
      hasBeenConnected = true;
      wasDisconnected = false;
    },
    disconnected() {
      setStatus("disconnected", "disconnected");
      app.dataset.connection = "down";
      channelConnected = false;
      if (!hassUp()) familiarSleep();
      updateSleepChip();
      wasDisconnected = true;
    },
    received(payload) {
      const data = payload?.data;
      if (!data) return;
      // How to listen to a call this Mac asked about (Familiar::CallAsk), from a
      // button pressed anywhere. The app ignores one meant for another device.
      if (data.kind === "call_answer") {
        answerCall(data);
        return;
      }
      if (data.kind === "conversation") {
        convoManager.applyBroadcast(data);
        voice?.onConversation();
        updateSleepChip(); // mode may have changed under the active thread
        // A live theme swap (`/familiar suki`) on the thread on screen has to
        // repaint the surface + pet now — applyBroadcast only touches the list.
        const convo = data.conversation;
        if (
          convo &&
          convo.id === currentConversationId &&
          convo.mode === "familiar"
        ) {
          applyFamiliarTheme(convo);
          // The hearth this screen is on was repointed at other groups (here or on
          // another device): re-scope every surface to the new watched set. The
          // chore hearth rewrites app.dataset.hearthTags; the feeds read it fresh.
          if (app.dataset.hearth === "true") {
            // A hearth set before groups went plural keeps its one group under
            // `chore_tag` (Conversation#chore_tags reads both); missing that
            // read the hearth as watching nothing on every update.
            const legacyTag = convo.metadata?.chore_tag;
            const nextTags = Array.isArray(convo.metadata?.chore_tags)
              ? convo.metadata.chore_tags
              : legacyTag ? [legacyTag] : [];
            choreHearth?.setTags(nextTags);
            hearthRings?.setTags(nextTags);
            hearthOmen?.setTags(nextTags);
            hearthDream?.setTags(nextTags);
            const hearthMeta = convo.metadata || {};
            choreHearth?.setHiddenFilter(hearthMeta.hidden_chore_filter || "");
            const dreamsOn = String(hearthMeta.chore_dreams) !== "false";
            choreHearth?.setChoreDreams(dreamsOn);
            hearthDream?.setChoreDreams(dreamsOn);
            const pace = paceFromMeta(hearthMeta);
            choreHearth?.setDreamPace(pace);
            choreHearth?.setPins(hearthMeta.pinned_chore_ids || []);
            choreHearth?.setHearthList(hearthMeta.hearth_list);
            // Its Familiar may have changed what's on it (a credit button, a
            // chore's groups) - ask again rather than guess which.
            choreHearth?.resync();
            hearthDream?.setPace(pace);
            choreHearth?.setDoer(String(hearthMeta.ask_who) === "true" ? "ask" : String(hearthMeta.doer_id || ""));
          }
        }
        return;
      }
      // A list connected to a hearth changed (Familiar::HearthList.broadcast!).
      if (data.kind === "hearth_list") {
        choreHearth?.onListChanged(data.list_id);
        return;
      }
      // A hearth's yells changed (Familiar::HearthYell.broadcast!): this hearth's
      // pet starts or stops shouting.
      if (data.kind === "hearth_yells") {
        if (app.dataset.hearth === "true" && data.conversation_id === currentConversationId) applyYells(data.yells);
        return;
      }
      // A sound a spell sent to this hearth by name (Familiar::HearthSound). Every
      // screen hears the broadcast; only the hearth it names plays it.
      if (data.kind === "hearth_sound") {
        if (app.dataset.hearth === "true" && data.conversation_id === currentConversationId) playHearthSound(data.notes);
        return;
      }
      if (data.kind === "conversation_read") {
        // Another device opened this thread. One person reading one message is
        // one event, so the count comes off here without anybody having to
        // dismiss it a second time.
        const readId = data.conversation_id;
        if (readId == null) return;
        drawerUnread.clear(readId);
        if (readId === currentConversationId) {
          // Includes the in-thread pip: the number on the jump button counts
          // what arrived while they were scrolled up, and that has been read
          // too now.
          unseenInCurrent = false;
          clearUnread();
        }
        convoManager?.render();
        repaintAppBadge();
        return;
      }
      if (data.kind === "familiar_expression") {
        // Mood is per-conversation now. Ignore a face broadcast for a thread
        // that isn't the one on screen — otherwise conversation A's mood would
        // paint over conversation B's pet.
        if (
          data.conversation_id != null &&
          data.conversation_id !== currentConversationId
        )
          return;
        if (data.transient) {
          // A transient overlay (e.g. "thinking"). Show it, but DON'T remember
          // it as the mood — when it clears we fall back to the real face.
          familiarHero?.setExpression(data.expression, { transient: true });
        } else {
          // A real mood change. Remember it as the wake/rest target so a later
          // reconnect restores this face rather than a stale one.
          familiarWakeExpr = data.expression;
          familiarHero?.setExpression(data.expression);
        }
        armIdleFaceReset(); // a face change is activity — restart the idle clock
        return;
      }
      if (data.kind === "familiar_pat") {
        if (data.conversation_id === currentConversationId) applyPat(data);
        return;
      }
      if (data.kind === "familiar_sleep") {
        // Familiar went to sleep — either a usage cap OR the Mac being unreachable
        // (TurnDispatcher sleeps on a failed deliver). Raise the chip AND put
        // the pet visibly to sleep: that clears the optimistic "thinking" face
        // the send set, so a failed turn reads as "asleep / can't reach me"
        // instead of leaving the familiar stuck mid-thought.
        sleepUntil = data.sleep_until || null;
        sleepWake = data.wake_string || null;
        sleepReason = data.reason || null;
        updateSleepChip();
        familiarSleep();
        return;
      }
      if (data.kind === "familiar_wake") {
        // The familiar woke — drop the chip and bring the face back to its mood.
        // Queued turns re-broadcast as they dispatch (queued → sent), so their
        // bubbles resolve on their own.
        sleepUntil = null;
        sleepWake = null;
        sleepReason = null;
        updateSleepChip();
        familiarWake();
        return;
      }
      if (data.kind === "omens") {
        omenStrip.setOmens(data.omens);
        hearthOmen?.setOmens(data.omens);
        ownMoods?.setOmens(data.omens);
        hearthDream?.setOmens(data.omens);
        return;
      }
      if (data.kind === "font_scale") {
        // Familiar changed it ("make the text bigger"). Apply here rather than
        // waiting for a reload — the whole point is that they see it happen.
        // The size is per device, so only the device that asked takes it.
        if (data.device && data.device === app.dataset.device) {
          applyFontScale(data.scale);
        }
        return;
      }
      if (data.kind === "message_deleted") {
        // Server deleted a message (e.g. Familiar side-effect-only reply
        // with no prose - the bubble had nothing to show). Remove
        // from cache + DOM so the user doesn't see a ghost.
        const convId = data.conversation_id;
        const msgId = data.message_id;
        waiting.refresh();
        if (convId != null && msgId != null) {
          const targetList =
            convId === currentConversationId ? messages : loadMessages(convId);
          const updated = removePersisted(convId, targetList, msgId);
          if (convId === currentConversationId) {
            messages = updated;
            const node = thread.querySelector(selectorForId(msgId));
            node?.remove();
          }
        }
        return;
      }
      if (data.kind === "message" && data.message) {
        const msg = data.message;
        const convId = msg.conversation_id;
        voice?.onMessage(msg);
        hearthVoice?.onMessage(msg);
        // Answered from the questions screen, so it isn't news.
        const onWaitingScreen = waiting.onMessage(msg);
        if (
          convId !== currentConversationId &&
          msg.direction === "inbound" &&
          hearthVoiceSent.has(Number(msg.metadata?.in_reply_to))
        ) {
          familiarKiosk?.onLive(msg);
        }
        // Persist to the message's conversation cache regardless of what's
        // currently visible — a background thread might get updated while
        // the user is looking at another one.
        // Except one from further back than the cache reaches, and anything for
        // a thread with no cache yet: opening that one fetches it whole.
        const cached = convId === currentConversationId ? messages : loadMessages(convId);
        const older =
          olderThanLoaded(cached, msg) &&
          !(convId === currentConversationId && nodeForServerMessage(msg));
        if (convId === currentConversationId) {
          if (!older) messages = upsertPersisted(convId, messages, msg);
        } else if (convId != null && cached.length && !older) {
          upsertPersisted(convId, cached, msg);
        }
        // The message already arrived; only its metadata moved (a reaction
        // landed on it). Repaint the bubble that's on screen and stop. It is
        // not new, so it must not count toward unread, raise a notice, make the
        // pet re-wear an old reply's mood, or pop that old bubble back up on
        // the kiosk. And only if it IS on screen: appending a message from
        // further back than the loaded window would drop it into the thread out
        // of nowhere. The cache above already has it either way.
        if (data.update) {
          if (convId === currentConversationId && nodeForServerMessage(msg)) {
            upsertMessage(msg);
          }
          noticeForReaction(data.reaction, msg, convId);
          return;
        }
        if (older) return;
        if (convId === currentConversationId) {
          receiveMessage(msg);
          // Familiar's reply text just started (or grew): drop the "thinking"
          // overlay and, if the reply opens with a [[mood:]], wear that face as
          // the words begin. onReplyStreaming filters out the "…" placeholder
          // and non-reply chips, so the pet keeps thinking until REAL words
          // stream — not the moment a placeholder/chip lands.
          if (msg.direction === "inbound") familiarHero?.onReplyStreaming(msg);
          // The kiosk has no thread to read this in, so it's the bubble over
          // the pet or the question card over the buttons.
          familiarKiosk?.onLive(msg);
          armIdleFaceReset(); // a new message is activity
          // Landed in the thread on screen. If they're looking at it and
          // sitting at the bottom, that's read — say so, so the icon doesn't
          // keep a count for something they've already seen.
          if (countsAsUnread(msg)) {
            unseenInCurrent = true;
            markCurrentReadIfCaughtUp();
          }
        } else if (!onWaitingScreen && drawerUnread.add(convId, msg)) {
          // Genuinely new and genuinely settled — `add` returns false for a
          // re-broadcast of something already counted, and for anything still
          // streaming, so a working Claude turn stays silent until it speaks.
          const chrome = convoManager.chromeFor(convId);
          unreadNotices.notify({
            convId,
            title: chrome?.name || "New message",
            body: previewOf(msg),
            icon: chrome?.icon || null,
          });
        }
        if (msg.created_at) convoManager.bumpActivity(convId, msg.created_at);
      }
    },
  });

  setInterval(
    () => {
      requestShellRefresh();
      checkForServiceWorkerUpdate();
      // A question that expires says nothing as it goes.
      waiting.refresh();
    },
    5 * 60 * 1000,
  );

  window.addEventListener("online", scheduleDrain);
  window.addEventListener("focus", scheduleDrain);
  watchLooking(markCurrentReadIfCaughtUp);

  async function refetchHistory() {
    if (!navigator.onLine || !messagesUrl) return;
    const convIdAtStart = currentConversationId;
    if (convIdAtStart == null) return;
    try {
      const url = new URL(messagesUrl, location.href);
      url.searchParams.set("conversation_id", String(convIdAtStart));
      const res = await fetch(url.toString(), {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
      });
      if (!res.ok) return;
      const payload = await res.json();
      // After the parse, not before — `res.json()` is its own await, and a
      // switch during it used to land this thread's history in the cache and
      // the DOM of whichever thread you'd moved to.
      if (convIdAtStart !== currentConversationId) return;

      const latest = Array.isArray(payload.messages) ? payload.messages : [];
      if (typeof payload.has_more === "boolean") hasMore = payload.has_more;
      if (!oldestLoadedId && latest[0]) oldestLoadedId = latest[0].id;
      const wasAtBottom = atBottom;
      latest.forEach((m) => {
        messages = upsertPersisted(convIdAtStart, messages, m);
        upsertMessage(m);
      });
      // Silently, so a reconnect doesn't replay an hour-old line — but an
      // unanswered question has to come back, or a sequence that stopped for
      // one is stranded with nothing on screen to finish it.
      familiarKiosk?.sync(messages);
      // `|| stickThroughLoad`: on a fresh switch the real messages arrive here
      // (empty cache), after the transient that already flipped wasAtBottom
      // false — so honor the load latch and pin regardless.
      // Unless they've been taken to a message meanwhile: the glide away from the
      // bottom still reads as being at it for its first few frames.
      if ((wasAtBottom || stickThroughLoad) && Date.now() >= revealUntil) scrollToBottom("auto");
    } catch (_) {}
  }

  // The omen strip is fed from exactly two places: `bootstrap.omens` on a
  // cold page load, and a live socket push of `kind: "omens"`. So it is only
  // ever as current as the socket, and anything raised or resolved while that
  // was down stayed wrong on screen until a hard reload - omens resolved
  // server-side still showing long after the fact.
  //
  // `GET /familiar/omens` already existed, was already routed, and already
  // returned exactly the shape `setOmens` wants; the dismiss POST was its
  // only caller. Omens belong to the person rather than the thread, so unlike
  // `refetchHistory` there is no conversation to guard against a switch
  // landing mid-fetch.
  async function refetchOmens() {
    if (!navigator.onLine) return;
    try {
      const res = await fetch("/familiar/omens", {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
      });
      if (!res.ok) return;
      const payload = await res.json();
      omenStrip.setOmens(payload?.omens);
      hearthOmen?.setOmens(payload?.omens);
      ownMoods?.setOmens(payload?.omens);
      hearthDream?.setOmens(payload?.omens);
    } catch (_) {}
  }

  // Tells Rails this window is on screen, so a push to the same device is held
  // back: iOS draws every Web Push as a banner (userVisibleOnly), so the only
  // way to avoid a double alert is not to send it. Said over the page's socket
  // when visibility changes and again on each reconnect; the server keeps it
  // fresh with socket pings, which a suspended page stops answering. A window
  // holding no push subscription can't be pushed to, so it says nothing.
  let presenceEndpoint = null;
  const sendPresence = (state) => {
    if (!presenceEndpoint || !Monitor.connected) return;
    try {
      Monitor.socket.perform("presence", { state: state, endpoint: presenceEndpoint });
    } catch (_) {}
  };
  const currentPresence = () => {
    sendPresence(document.visibilityState === "visible" ? "visible" : "hidden");
  };
  const startPresence = () => {
    familiarSubscriptionEndpoint().then((endpoint) => {
      presenceEndpoint = endpoint;
      currentPresence();
    });
  };
  const stopPresence = () => sendPresence("hidden");
  Monitor.subscribe("familiar-presence", { connected: currentPresence });
  if (document.visibilityState === "visible") startPresence();
  window.addEventListener("pagehide", stopPresence);

  document.addEventListener("visibilitychange", async () => {
    if (document.visibilityState === "visible") {
      startPresence();
      scheduleDrain();
      refetchHistory();
      refetchOmens();
      // The strip is only as current as the socket. A chip cleared on another
      // device while this one was backgrounded is a broadcast that arrived at
      // a frozen page, and if the socket never dropped there is no reconnect
      // to hydrate on - so the phone goes on showing work that finished hours
      // ago, and dismissing it there does nothing anybody can see.
      familiarProcesses?.hydrate();
      // Coming back to the app IS opening it, even though nothing navigated
      // and nothing switched. Anything that arrived in this thread while it
      // was backgrounded is on screen the moment they look, so this is the
      // point the record has to catch up — and the point the icon's number
      // stops being true.
      markCurrentReadIfCaughtUp();
      requestShellRefresh();
      checkForServiceWorkerUpdate();
      reloadIfDeployed();
      // Re-validate push on every return-to-app (mirrors whisper.js): recovers
      // a subscription iOS silently dropped while backgrounded, re-syncs the
      // (possibly rotated) endpoint to the server, and repaints the Settings
      // row from the true current state instead of the stale load-time paint.
      const notifyState = await ensureFamiliarServiceWorker();
      refreshNotifyBtn(notifyState);
    } else {
      stopPresence();
    }
  });

  setInterval(scheduleDrain, 30_000);

  // ---------- service worker + shell sync ----------

  function setSyncBadge(text, state) {
    if (!syncBadge) return;
    syncBadge.textContent = text;
    syncBadge.dataset.state = state || "";
  }

  // Everything that sits ON TOP of the thread. Reloading out from under one of
  // these throws away whatever it was in the middle of — a conversation being
  // renamed, a reminder half-edited, a photo being read.
  const OVERLAYS = [
    "dialog[open]",
    ".familiar-drawer.open",
    "[data-conversation-actions-menu]:not([hidden])",
    "[data-familiar-face-popover]:not([hidden])",
    "[data-familiar-slash-popover]:not([hidden])",
    ".familiar-msg-menu:not([hidden])",
    ".familiar-image-viewer",
    "[data-familiar-waiting]:not([hidden])",
  ];

  function overlayOpen() {
    return OVERLAYS.some((sel) => !!document.querySelector(sel));
  }

  // The app is in a state where losing the page costs nothing: parked at the
  // newest message, nothing open over it, nothing typed and nothing waiting to
  // go out. Scrolled UP is deliberately not quiet — somebody reading back
  // through a conversation loses their place, and the scroll position is the
  // one thing a reload cannot restore.
  const idleReload = initIdleReload({
    reload: hardReload,
    quiet: () =>
      atBottom &&
      !overlayOpen() &&
      !input?.value.trim() &&
      queuedCount() === 0,
  });

  // A wall screen takes an update by itself, after a countdown anyone using it
  // keeps resetting. Held while anything is open over the hearth or the pad.
  const reloadCountdown = initReloadCountdown({
    el: document.querySelector("[data-reload-countdown]"),
    reload: hardReload,
    held: () => overlayOpen() || !!document.querySelector("[data-hearth-tag-picker]:not([hidden]), [data-kiosk-picker]:not([hidden])"),
  });

  function setUpdateAvailable(v) {
    if (!reloadBtn) return;
    reloadBtn.classList.toggle("has-update", !!v);
    if (v) {
      reloadBtn.setAttribute("title", "Update ready — tap to reload");
      reloadBtn.setAttribute("aria-label", "Update ready — tap to reload");
      // Nobody may ever come back to press it. See idle_reload.js.
      idleReload.arm();
    } else {
      reloadBtn.setAttribute("title", "Reload");
      reloadBtn.setAttribute("aria-label", "Reload");
      idleReload.disarm();
    }
  }

  // Actually-hard reload. The naive version (`caches.delete` + `location.reload`)
  // still lets the SW serve the OLD assets on the reloaded page — because
  //   (a) we never asked the browser to re-fetch the SW file itself, so
  //       an updated SW that's been deployed has never been installed;
  //   (b) we told any waiting SW to `skipWaiting` but didn't wait for it
  //       to activate, so the reload could beat the swap;
  //   (c) `location.reload()` on iOS PWA standalone doesn't always bypass
  //       HTTP-layer caches — a URL cache-buster param does.
  // A wall screen nobody navigates never re-fetches its own shell, so it can't
  // hear about a deploy the way a phone does. It asks instead, whenever its
  // socket connects (a deploy restarts the server) or the screen wakes, and
  // starts the reload countdown when a fresh page would carry a different
  // version from its own. Once per version per tab, so a reload that still
  // lands on the old page can't loop, and a paused countdown stays paused.
  async function reloadIfDeployed() {
    if (!isKiosk || !app.dataset.versionUrl) return;
    const mine = document.querySelector('meta[name="familiar-version"]')?.content;
    if (!mine) return;

    let version = null;
    try {
      const res = await fetch(app.dataset.versionUrl, {
        credentials: "same-origin",
        cache: "no-store",
        headers: { Accept: "application/json" },
      });
      if (!res.ok) return;
      version = (await res.json())?.version;
    } catch (_) {
      return;
    }
    takeUpdate(version);
  }

  // A newer build is waiting: count down to it, once, if it's one this tab
  // hasn't already run (see reload_countdown.js#updateWanted).
  function takeUpdate(version) {
    const mine = document.querySelector('meta[name="familiar-version"]')?.content;
    // A deploy is when a new Hearth app is published too; the app checks for
    // one and installs it once the screen is idle.
    if (version && version !== mine) checkForUpdate();
    if (updateWanted(version, mine)) reloadCountdown.start();
  }

  // Rejects, leaving the page untouched, unless the server is already handing
  // out the real shell. Every caller retries a rejection on its own clock.
  //
  // The caches are left alone. The worker answers the cache-busted navigation
  // from the server and keeps what it gets, replacing the offline copy only
  // once the new one is complete, so a screen that reloads on a bad connection
  // still has the build before to open offline.
  async function hardReload() {
    // (c) Cache-buster forces the navigation itself past any HTTP cache, and
    // past the worker's kept shell (familiar_worker.js#serveShell), which is
    // what lets the check below see the server rather than the copy. Uses
    // `replace` so the buster URL doesn't clutter back-history, and the page
    // strips it again once it's up (see the top of this file).
    const url = new URL(location.href);
    url.searchParams.set("_bust", Date.now().toString(36));
    if (!(await pageReady(url.toString()))) throw new Error("server not ready");

    try {
      const reg = await navigator.serviceWorker?.getRegistration("/");

      if (reg) {
        // (a) Ask the browser to re-fetch the SW script and, if it's
        // different, install it. This is what actually pulls in a newer
        // SW file after a deploy.
        try {
          await reg.update();
        } catch (_) {}

        // (b) Any waiting SW: activate it and wait for the swap to land.
        if (reg.waiting) {
          const waited = new Promise((resolve) => {
            const w = reg.waiting;
            if (!w) return resolve();
            const done = () => {
              if (w.state === "activated" || w.state === "redundant") resolve();
            };
            w.addEventListener("statechange", done);
            w.postMessage({ action: "skip_waiting" });
            // Belt-and-suspenders: don't hang forever if statechange never fires.
            setTimeout(resolve, 2500);
          });
          await waited;
        }
      }
    } catch (_) {}

    location.replace(url.toString());
  }

  // How long the arrows turn before the button admits nothing happened.
  // `location.replace` does not reject when there's no connection — it just
  // never navigates — so on a dead link this timer is the only thing that ends
  // the spin. Generous, because a slow reload that DOES land shouldn't get
  // called a failure on the way.
  const RELOAD_STALL_MS = 12_000;

  let reloadTimer = null;

  function setReloading(on) {
    if (!reloadBtn) return;
    reloadBtn.classList.toggle("is-reloading", on);
    reloadBtn.setAttribute("aria-busy", on ? "true" : "false");
  }

  function reloadStalled() {
    reloadTimer = null;
    setReloading(false);
    if (!reloadBtn) return;

    // Put back whatever setUpdateAvailable last wrote rather than assuming
    // "Reload" — an update may well still be queued behind this.
    const title = reloadBtn.getAttribute("title");
    reloadBtn.classList.add("is-stalled");
    reloadBtn.setAttribute(
      "title",
      "Reload didn't go through - tap to try again",
    );
    setTimeout(() => {
      reloadBtn.classList.remove("is-stalled");
      reloadBtn.setAttribute("title", title);
    }, 3000);
  }

  // Deliberately nothing awaits this before the user can carry on: the spin is
  // the whole feedback, and the reload runs exactly as it did before.
  async function onReloadTap() {
    if (reloadTimer) return; // already going — a second tap changes nothing

    setReloading(true);
    reloadTimer = setTimeout(reloadStalled, RELOAD_STALL_MS);
    try {
      await hardReload();
      // No clearTimeout on the happy path: the navigation is in flight and the
      // timer dies with the document. Stopping the spin here would blink the
      // icon back to rest mid-swap.
    } catch (_) {
      clearTimeout(reloadTimer);
      reloadStalled();
    }
  }

  reloadBtn?.addEventListener("click", onReloadTap);

  // ⌘R in the app reloads the way the button does. Cancelling the event is
  // what tells the app this page took it (AppModel#reloadShortcut).
  window.addEventListener("familiar:reload", (e) => {
    e.preventDefault();
    onReloadTap();
  });

  // bfcache restores the DOM exactly as it was, spinner included, on a page
  // that is very much not reloading any more.
  window.addEventListener("pageshow", (e) => {
    if (!e.persisted) return;

    clearTimeout(reloadTimer);
    reloadTimer = null;
    setReloading(false);
    reloadBtn?.classList.remove("is-stalled");
  });

  // Populate the "sw" version footer in the drawer. Asks the active
  // service worker for its version; the SW replies via a broadcast
  // (kind: "sw_version") which lands in the onShellSync handler below.
  async function requestSwVersion() {
    try {
      const reg = await navigator.serviceWorker?.getRegistration("/");
      const sw = reg?.active;
      const el = document.querySelector("[data-familiar-version-sw]");
      if (!sw) {
        if (el) el.textContent = "(none)";
        return;
      }
      sw.postMessage({ action: "get_version" });
    } catch (_) {}
  }
  requestSwVersion();

  onShellSync((data) => {
    if (data.kind === "shell_synced") {
      setSyncBadge("", "ok");
    } else if (data.kind === "shell_sync_failed") {
      setSyncBadge("sync failed", "failed");
    } else if (data.kind === "shell_updated") {
      // The kiosk takes it by itself instead, after the countdown. Its header is
      // hidden, so the "!" badge has nowhere to appear and there's no reload
      // button to press — a wall tablet nobody navigates would otherwise sit on
      // the shell it booted with forever. Anything unanswered on screen comes
      // back: that's what familiarKiosk.sync restores after the load.
      // An older worker's broadcast doesn't say which build it found, so ask
      // the server.
      if (isKiosk) data.version ? takeUpdate(data.version) : reloadIfDeployed();
      else setUpdateAvailable(true);
    } else if (data.kind === "sw_version") {
      const el = document.querySelector("[data-familiar-version-sw]");
      if (el) el.textContent = (data.cache || "?").replace(/^familiar-/, "");
    }
  });

  let hadInitialController = !!navigator.serviceWorker?.controller;
  navigator.serviceWorker?.addEventListener("controllerchange", () => {
    if (!hadInitialController) {
      hadInitialController = true;
      return;
    }
    // A wall screen asks the server instead: the shell version covers the
    // worker too, so a new one that matters comes with a new version, and one
    // that doesn't is no reason to reload the wall.
    if (isKiosk) reloadIfDeployed();
    else setUpdateAvailable(true);
  });

  await registerServiceWorker();
  const initialNotifyState = await ensureFamiliarServiceWorker();

  // ---------- notifications button ----------

  async function refreshNotifyBtn(knownState, note) {
    if (!notifyBtn) return;
    const state = knownState || (await checkFamiliarNotificationStatus());
    const on = state === "subscribed";
    const settled = state === "denied" || state === "unsupported";
    notifyBtn.textContent = on ? "On" : "Off";
    notifyBtn.setAttribute("aria-pressed", String(on));
    notifyBtn.classList.toggle("on", on);
    notifyBtn.disabled = settled;
    if (notifyHint) notifyHint.textContent = note || NOTIFY_HINTS[state] || "";
  }

  function surfaceLocal(body, kind = "system") {
    const stub = {
      id: `local-${Date.now()}-${Math.random().toString(36).slice(2)}`,
      conversation_id: currentConversationId,
      direction: "inbound",
      state: "delivered",
      body: body,
      created_at: new Date().toISOString(),
      metadata: { kind: kind, local: true },
      attachments: [],
    };
    upsertMessage(stub);
    if (atBottom) scrollToBottom("smooth");
  }

  // Outcomes land in the hint rather than as a bubble in the thread. They used
  // to be `surfaceLocal` messages, which was right for a header icon and is
  // wrong from inside a modal: the confirmation for the tap you just made
  // renders on a screen you are not looking at.
  notifyBtn?.addEventListener("click", async () => {
    const state = await checkFamiliarNotificationStatus();
    if (state === "unsupported" || state === "denied") {
      refreshNotifyBtn(state);
      return;
    }
    if (state === "subscribed") {
      await unregisterFamiliarNotifications();
      refreshNotifyBtn("unsubscribed");
      return;
    }
    const result = await registerFamiliarNotifications();
    if (result && result.success) {
      refreshNotifyBtn("subscribed");
    } else {
      const reason = (result && result.error) || "unknown error";
      refreshNotifyBtn(null, `Couldn't turn them on: ${reason}`);
    }
  });

  refreshNotifyBtn(initialNotifyState);

  scheduleDrain();

  setTimeout(() => {
    if (syncBadge?.dataset.state === "syncing") setSyncBadge("", "");
  }, 4000);
});
