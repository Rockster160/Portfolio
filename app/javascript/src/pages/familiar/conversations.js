// Conversation list + drawer UI + new/rename/archive/adopt-session flows.
//
// The API surface for index.js is intentionally narrow: initialise once
// with the config + callbacks, then react to a single `onSwitch(convId)`
// stream. All server calls, DOM management, and modal handling happen
// inside — index.js doesn't need to know about drawer state.

import { claudeStatusText } from "./claude_status";

const CONVOS_KEY = "familiar:conversations:v1";
const CURRENT_KEY = "familiar:current_conversation:v1";

function csrfMetaToken() {
  return document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
}

// What to call a thread in the list, the header, and the menu. `name` is
// already the server's resolved display name; `familiar_name` is the fallback for
// a Familiar thread that was never given one, so an unnamed Suki thread reads
// "Suki".
//
// The last resort walks to the account's own default pet rather than a
// literal — naming somebody else's companion is worse than being vague.
// A hearth is its own surface (/hearth), never a chat-drawer row — but it is still
// a real conversation, the one the hearth page is open ON, so it stays in the
// data and is filtered only where the drawer list is painted.
function isHearthConvo(convo) {
  return !!convo?.metadata && String(convo.metadata.hearth) === "true";
}

function convoLabel(convo) {
  if (convo?.name) return convo.name;
  if (convo?.familiar_name) return convo.familiar_name;

  const theme = document.querySelector(".familiar-app")?.dataset.defaultFamiliarTheme;
  return familiarThemes()[theme]?.name || "Conversation";
}

// Modes that run on the owner's Mac and therefore have a working directory.
// Mirrors Conversation::MAC_MODES.
const MAC_MODES = ["claude", "bash"];

// Choices in the new-conversation menu that aren't a mode of their own: a
// Claude thread opened on the laptop in auto mode, the way `cn` opens one.
const NEW_CHOICES = {
  claude_laptop: { mode: "claude", machine: "laptop", permissionMode: "auto" },
};

// What a menu choice creates: its mode, and the machine and permission mode it
// asks for, when it asks for one.
function newChoice(value) {
  return NEW_CHOICES[value] || { mode: value, machine: null, permissionMode: null };
}

// A bell with a line through it, drawn in the row's own muted colour so it reads
// as ambient state beside the name rather than as a warning.
const MUTED_ICON = `<svg viewBox="0 0 16 16" width="11" height="11" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6.5 13.5a1.6 1.6 0 0 0 3 0"/><path d="M4 11h8l-1-1.5V7a3 3 0 0 0-5.2-2"/><path d="M5 7v2.5L4 11"/><path d="M2.5 2.5l11 11"/></svg>`;

// The pet table the server rendered onto `.familiar-app` (FamiliarHelper#familiar_themes_json).
// Read here as well as in index.js — same single attribute, so there's still one
// source of truth; the drawer just needs it to show which pet a row belongs to.
let themeTable = null;

function familiarThemes() {
  if (themeTable) return themeTable;
  try {
    themeTable = JSON.parse(
      document.querySelector(".familiar-app")?.dataset.familiarThemes || "{}",
    );
  } catch (e) {
    themeTable = {};
  }
  return themeTable;
}

// A Familiar row leads with its pet's face rather than the mode chip: every one of
// them says "familiar", so the chip carries no information while the face is the
// whole question ("which of these is Suki?").
function convoBadge(convo) {
  const chrome = convo?.mode === "familiar" && familiarThemes()[convo.familiar_theme];
  if (!chrome) {
    return `<span class="familiar-convo-mode" data-mode="${escapeAttr(convo.mode)}">${escapeAttr(convo.mode)}</span>`;
  }

  return `<img class="familiar-convo-avatar" src="${escapeAttr(chrome.avatar)}" alt="${escapeAttr(chrome.name)}" loading="lazy">`;
}

// Shared fetch helper. Keeps CSRF/credentials boilerplate out of every
// call site. `body` is JSON-stringified when present.
async function apiCall(url, method, body) {
  const options = {
    method,
    credentials: "same-origin",
    headers: {
      Accept:         "application/json",
      "X-CSRF-Token": csrfMetaToken(),
    },
  };
  if (body != null) {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  const res = await fetch(url, options);
  if (!res.ok) throw new Error(`http_${res.status}`);
  if (res.status === 204) return null;
  return res.json();
}

function loadCurrentId() {
  try { return localStorage.getItem(CURRENT_KEY); }
  catch (e) { return null; }
}

function saveCurrentId(id) {
  try { localStorage.setItem(CURRENT_KEY, String(id)); }
  catch (e) {}
}

function loadCachedList() {
  try {
    const raw = JSON.parse(localStorage.getItem(CONVOS_KEY) || "[]");
    return Array.isArray(raw) ? raw : [];
  } catch (e) { return []; }
}

function saveCachedList(list) {
  try { localStorage.setItem(CONVOS_KEY, JSON.stringify(list)); }
  catch (e) {}
}

export class ConversationManager {
  constructor({
    conversationsUrl,
    claudeSessionsUrl,
    initialConversationId,
    pinnedConversationId,
    initialConversations,
    onSwitch,
    prefillComposer,
    sendCommand,
    unreadFor,
    onConversations,
    onMuteChange,
  }) {
    this.conversationsUrl   = conversationsUrl;
    this.claudeSessionsUrl  = claudeSessionsUrl;
    this.onSwitch           = onSwitch;
    // Prefill hook so drawer menu actions like `/rename ` can drop a
    // partial command into the composer for the user to complete.
    this.prefillComposer    = prefillComposer || (() => {});
    // Programmatic send — auto-fires slash commands like `/adopt <name>`
    // straight at a target conversation so the user doesn't have to
    // pick, then confirm, then hit send. Optimistic by design.
    this.sendCommand        = sendCommand || (() => {});
    // Read-only accessor for the current unread count per conversation
    // (Map-backed in index.js). Rendered as a badge on each row.
    this.unreadFor          = unreadFor || (() => 0);
    this.onConversations    = onConversations || null;
    // A thread muted or unmuted, here or on another device: its count goes to
    // nothing and the badges repaint.
    this.onMuteChange       = onMuteChange || (() => {});
    // A hearth stays IN this list — it is a real conversation the hearth page is
    // open ON, so its id has to resolve for lookups, config saves and the chore
    // fetch. It is kept out of the DRAWER in render() instead; filtering it from
    // the data here left the hearth page with no current conversation at all.
    this.conversations      = (
      initialConversations && initialConversations.length
        ? initialConversations
        : loadCachedList()
    );
    // Resolve initial id, most-specific first. A pinned id comes from an
    // explicit `?conversation_id=` — a request rather than a guess, so it beats
    // whatever this browser happened to have open last; that's what makes a
    // link to a thread land on that thread. Otherwise the last-viewed one from
    // localStorage, then the server's pick, then anything at all.
    const pinned = this.conversations.find((c) => c.id === pinnedConversationId);
    const preferred = String(loadCurrentId() || "");
    const validPreferred = this.conversations.find((c) => String(c.id) === preferred);
    this.currentId =
      pinned?.id ??
      (validPreferred ? Number(preferred) : null) ??
      initialConversationId ??
      this.conversations[0]?.id ??
      null;

    this.menuTargetId = null;
    // Resolved server-side (see Conversation.primary_for) and filled in by
    // the first refresh. Null until then, which only means the marker is absent
    // for a beat on a cold open — the rule needs the whole list to answer, and
    // re-deriving it here would be a second copy of it to keep in step.
    this.primaryId = null;
    this.bindDom();
    this.render();
    saveCurrentId(this.currentId);
    saveCachedList(this.conversations);

    // Refresh from server in the background so a stale localStorage cache
    // doesn't linger — never blocks first paint.
    this.refresh().catch(() => {});
  }

  bindDom() {
    this.drawer     = document.querySelector("[data-familiar-drawer]");
    this.backdrop   = document.querySelector("[data-familiar-drawer-backdrop]");
    this.list       = document.querySelector("[data-familiar-convo-list]");
    this.nameEl     = document.querySelector("[data-familiar-convo-name]");
    this.modeEl     = document.querySelector("[data-familiar-mode-chip]");
    this.composer      = document.querySelector("[data-familiar-composer]");
    this.speakImg     = document.querySelector("[data-familiar-composer-avatar-speak]");
    this.pwdBar        = document.querySelector("[data-familiar-pwd]");
    this.pwdPath       = document.querySelector("[data-familiar-pwd-path]");
    this.pwdMode       = document.querySelector("[data-familiar-pwd-mode]");
    // Only Speak needs a runtime image src; Claude and Bash are set
    // statically by the template (Byte image + `$` text respectively).
    if (this.speakImg && !this.speakImg.getAttribute("src")) {
      this.speakImg.setAttribute("src", "/favicon/apple-touch-icon.png");
    }
    this.newModal   = document.querySelector("[data-familiar-new-modal]");
    this.newForm    = document.querySelector("[data-familiar-new-form]");
    this.menuModal  = document.querySelector("[data-familiar-convo-menu]");
    this.menuTitle  = document.querySelector("[data-familiar-menu-title]");
    this.adoptModal = document.querySelector("[data-familiar-adopt-modal]");
    this.adoptList  = document.querySelector("[data-familiar-adopt-list]");
    this.adoptHint  = document.querySelector("[data-familiar-adopt-hint]");
    this.familiarModal = document.querySelector("[data-familiar-modal]");

    document.querySelector("[data-familiar-drawer-toggle]")?.addEventListener("click", () => this.openDrawer());
    document.querySelector("[data-familiar-drawer-close]")?.addEventListener("click",  () => this.closeDrawer());
    this.backdrop?.addEventListener("click", () => this.closeDrawer());
    document.querySelector("[data-familiar-new-convo]")?.addEventListener("click", () => this.openNewModal());
    document.querySelector("[data-familiar-new-cancel]")?.addEventListener("click", () => this.newModal?.close());
    this.newForm?.addEventListener("submit", (e) => this.handleCreateSubmit(e));
    document.querySelector("[data-familiar-new-mode]")
      ?.addEventListener("change", () => {
        this.syncNewFamiliarRow();
        this.loadWorkspaces();
      });

    document.querySelector("[data-familiar-menu-close]")?.addEventListener("click", () => this.menuModal?.close());
    this.pwdMode?.addEventListener("click", () => this.togglePermissionMode());
    document.querySelector("[data-familiar-menu-rename]")?.addEventListener("click", () => this.handleRename());
    document.querySelector("[data-familiar-menu-primary]")?.addEventListener("click", () => this.handleMakePrimary());
    document.querySelector("[data-familiar-menu-familiar]")?.addEventListener("click", () => this.handleFamiliarOpen());
    document.querySelector("[data-familiar-menu-mute]")?.addEventListener("click", () => this.handleMute());
    document.querySelector("[data-familiar-menu-archive]")?.addEventListener("click", () => this.handleArchive());
    document.querySelector("[data-familiar-adopt-close]")?.addEventListener("click", () => this.adoptModal?.close());
    document.querySelector("[data-familiar-close]")?.addEventListener("click", () => this.familiarModal?.close());
    document.querySelectorAll("[data-familiar-pick]").forEach((btn) => {
      btn.addEventListener("click", () => this.handleFamiliarPick(btn.dataset.familiarPick));
    });
  }

  currentConversation() {
    return this.conversations.find((c) => c.id === this.currentId) || null;
  }

  isMuted(id) {
    return this.conversations.find((c) => c.id === id)?.metadata?.muted === true;
  }

  // Name + face for one conversation, for anything OUTSIDE the drawer that has
  // to say which thread something happened in. Goes through the same label
  // fallback and the same theme table the rows do, so an unread notice can't
  // end up calling a thread something the list doesn't.
  chromeFor(id) {
    const convo = this.conversations.find((c) => c.id === id);
    if (!convo) return null;

    const chrome = convo.mode === "familiar" && familiarThemes()[convo.familiar_theme];
    return { name: convoLabel(convo), icon: chrome ? chrome.avatar : null };
  }

  // ---------- server sync ----------

  async refresh() {
    try {
      const data = await apiCall(this.conversationsUrl, "GET");
      if (data && Array.isArray(data.conversations)) {
        // The drawer list leaves hearths out, but a hearth page is open ON one —
        // so the thread we're currently on has to survive a refresh even when
        // the server list doesn't carry it. Without this the hearth drops out of
        // the list, currentConversation() goes null, and the fallback below
        // switches the wall off its own hearth to the default chat thread.
        const open = this.currentConversation();
        let next = data.conversations;
        if (open && !next.some((c) => c.id === open.id)) next = [open, ...next];
        this.conversations = next;
        if (data.primary_id != null) this.primaryId = data.primary_id;
        saveCachedList(this.conversations);
        // If our current id disappeared server-side (archived elsewhere),
        // fall back to the server-declared default.
        if (!this.currentConversation() && data.default_id) {
          this.switchTo(data.default_id);
        }
        // Fresh server-side unread counts came with that list. This is what
        // catches up a session that was backgrounded — no broadcast arrives
        // while the page is asleep, so live counting alone would miss
        // everything that landed in the meantime.
        this.onConversations?.(this.conversations);
        this.render();
      }
    } catch (e) {}
  }

  async createConversation({ name, mode, familiarTheme, cwd, machine = null, permissionMode = null }) {
    const created = await apiCall(this.conversationsUrl, "POST", {
      name,
      mode,
      familiar_theme: mode === "familiar" ? familiarTheme : null,
      // Only the Mac modes have a working directory; the server ignores it for
      // the others, and sending it anyway would just be noise on the wire.
      cwd: MAC_MODES.includes(mode) ? cwd : null,
      machine,
      permission_mode: permissionMode,
    });
    if (!created || !created.id) return null;
    // Upsert into local cache and switch to it.
    this.conversations = [created, ...this.conversations.filter((c) => c.id !== created.id)];
    saveCachedList(this.conversations);
    this.switchTo(created.id);
    this.render();
    return created;
  }

  async updateConversation(id, attrs) {
    const url = this.conversationsUrl.replace(/\/?$/, "") + "/" + id;
    const updated = await apiCall(url, "PATCH", attrs);
    if (!updated) return null;
    const idx = this.conversations.findIndex((c) => c.id === id);
    if (idx >= 0) this.conversations[idx] = updated;
    saveCachedList(this.conversations);
    this.render();
    return updated;
  }

  // Optimistic archive: strip the conversation from the local list + jump
  // to a survivor immediately, then fire the DELETE. If the server rejects,
  // put it back and re-render. Matches the "assume it will work" pattern —
  // the drawer feels instant instead of stalling on a network round-trip.
  async archiveConversation(id) {
    const idx = this.conversations.findIndex((c) => c.id === id);
    if (idx < 0) return;
    const removed = this.conversations[idx];
    const wasCurrent = this.currentId === id;

    // Optimistic removal + jump.
    this.conversations = this.conversations.filter((c) => c.id !== id);
    saveCachedList(this.conversations);
    if (wasCurrent) {
      const next = this.conversations[0]?.id;
      if (next) this.switchTo(next);
      else this.render();
    } else {
      this.render();
    }

    // Confirm with the server; roll back on failure so the user doesn't
    // silently think it archived when the API rejected them.
    const url = this.conversationsUrl.replace(/\/?$/, "") + "/" + id;
    try {
      await apiCall(url, "DELETE");
      // If we ended up with an empty list AND we were on the archived
      // conversation, refresh so the server can default us somewhere.
      if (wasCurrent && this.conversations.length === 0) {
        await this.refresh();
      }
    } catch (err) {
      this.conversations.splice(idx, 0, removed);
      saveCachedList(this.conversations);
      if (wasCurrent) this.switchTo(id);
      else this.render();
      alert(`Archive failed: ${err.message || err}`);
    }
  }

  // Server-broadcast conversation-lifecycle event (create/update/archive).
  applyBroadcast(payload) {
    if (!payload) return;
    const convo = payload.conversation;
    if (!convo) return;
    // A hearth's own broadcast (its theme or groups changed on another device)
    // still updates the cached record so the hearth page stays current. It is
    // render() that keeps a hearth off the drawer, not this.

    // Somebody set it on another device. Only the thread that GAINED the flag
    // is acted on — the one that lost it broadcasts too, and reading that as
    // "nobody is primary" would blank the marker in whichever order the two
    // arrived.
    if (convo.primary === true) this.primaryId = convo.id;

    if (payload.event === "archived") {
      this.conversations = this.conversations.filter((c) => c.id !== convo.id);
      // The primary one got archived. Clearing rather than picking a successor:
      // the server owns that rule, and the refresh below answers it properly.
      if (this.primaryId === convo.id) {
        this.primaryId = null;
        this.refresh().catch(() => {});
      }
    } else {
      const idx = this.conversations.findIndex((c) => c.id === convo.id);
      const wasMuted = idx >= 0 && this.isMuted(convo.id);
      if (idx >= 0) this.conversations[idx] = convo;
      else this.conversations.unshift(convo);
      if (idx >= 0 && wasMuted !== this.isMuted(convo.id)) this.onMuteChange(convo.id);
      // Keep sort roughly by last activity (server already does this on
      // fetch — this is a best-effort local reorder for freshness).
      this.conversations.sort((a, b) => {
        const at = a.last_message_at ? Date.parse(a.last_message_at) : 0;
        const bt = b.last_message_at ? Date.parse(b.last_message_at) : 0;
        return bt - at;
      });
    }
    saveCachedList(this.conversations);
    this.render();
  }

  // Bump the local ordering when a new message lands in a conversation so
  // an actively-chatted thread floats to the top without a server round-trip.
  bumpActivity(convId, iso) {
    const idx = this.conversations.findIndex((c) => c.id === convId);
    if (idx < 0) return;
    this.conversations[idx] = { ...this.conversations[idx], last_message_at: iso };
    this.conversations.sort((a, b) => {
      const at = a.last_message_at ? Date.parse(a.last_message_at) : 0;
      const bt = b.last_message_at ? Date.parse(b.last_message_at) : 0;
      return bt - at;
    });
    saveCachedList(this.conversations);
    this.render();
  }

  // ---------- rendering ----------

  render() {
    const convo = this.currentConversation();
    if (this.nameEl && convo) this.nameEl.textContent = convoLabel(convo);
    if (this.modeEl && convo) {
      this.modeEl.textContent = convo.mode;
      this.modeEl.dataset.mode = convo.mode;
    }
    // Top-level active-mode marker so page-wide CSS can gate on it
    // (e.g. hide the pwd/session banner when we're chatting with Familiar).
    const app = document.querySelector(".familiar-app");
    if (app && convo) app.dataset.activeMode = convo.mode;
    // Composer mode marker drives colour + chip toggling via CSS
    // ([data-mode="bash"] etc). Set the chip image src for modes that
    // use an image (Speak). The pet's avatar to the left never changes.
    if (this.composer && convo) {
      this.composer.dataset.mode = convo.mode;
      if (this.modeImg) {
        const src = this.modeChipSrc[convo.mode];
        if (src) this.modeImg.setAttribute("src", src);
        else this.modeImg.removeAttribute("src");
      }
      // Bash is a shell REPL — kill auto-capitalize/correct/spellcheck so
      // commands, flags, and paths aren't mangled; restore the prose assists
      // for every other mode. (Server-renders the same for the initial mode.)
      const inputEl = this.composer.querySelector("[data-familiar-input]");
      if (inputEl) {
        const bash = convo.mode === "bash";
        inputEl.setAttribute("autocapitalize", bash ? "none" : "sentences");
        inputEl.setAttribute("autocorrect", bash ? "off" : "on");
        inputEl.setAttribute("spellcheck", bash ? "false" : "true");
      }
    }
    // Header subtitle: cwd (defaults to Portfolio) + adopted Claude
    // session name (if any). The Mac pushes both into
    // conversation.metadata; when neither is known yet we still show the
    // Portfolio default so the header block never feels empty.
    if (this.pwdBar && this.pwdPath && convo) {
      const cwd = (convo.metadata && convo.metadata.cwd) || "~/code/Portfolio";
      this.pwdPath.textContent = shortHome(cwd);
      this.pwdBar.dataset.visible = "true";

      const sessionWrap = document.querySelector("[data-familiar-pwd-session]");
      const sessionName = document.querySelector("[data-familiar-pwd-session-name]");
      const name        = convo.metadata && convo.metadata.claude_session_name;
      if (sessionWrap && sessionName) {
        if (name && String(name).trim()) {
          sessionName.textContent = name;
          sessionWrap.hidden = false;
        } else {
          sessionWrap.hidden = true;
        }
      }

      const statusEl = document.querySelector("[data-familiar-pwd-status]");
      if (statusEl) {
        const status = claudeStatusText(convo);
        statusEl.textContent = status;
        statusEl.hidden = !status;
      }

      // "watching N" chip when the Mac has active WatchStreamer streams
      // for this conversation. Silent when zero.
      let watchChip = document.querySelector("[data-familiar-pwd-watching]");
      if (!watchChip) {
        watchChip = document.createElement("span");
        watchChip.className = "familiar-pwd-watching";
        watchChip.setAttribute("data-familiar-pwd-watching", "");
        watchChip.hidden = true;
        this.pwdBar.appendChild(watchChip);
      }
      const watching = Number(convo.metadata && convo.metadata.watching_count) || 0;
      if (watching > 0) {
        watchChip.textContent = `👁 watching ${watching}`;
        watchChip.hidden = false;
      } else {
        watchChip.hidden = true;
      }

      // Permission-mode chip — only meaningful for Claude mode (the one whose
      // tool calls route through the Mac's approval hook).
      if (this.pwdMode) {
        const isClaude = convo.mode === "claude";
        this.pwdMode.hidden = !isClaude;
        if (isClaude) this.setPwdModeUI(this.permissionModeFor(convo));
      }
    }

    if (!this.list) return;
    this.list.innerHTML = "";
    // Hearths are their own kind of surface, not chat threads, so they never get
    // a drawer row — even though they live in `this.conversations`.
    this.conversations
      .filter((c) => !isHearthConvo(c))
      .forEach((c) => this.list.appendChild(this.renderConvoRow(c)));
  }

  permissionModeFor(convo) {
    return convo && convo.metadata && convo.metadata.permission_mode === "auto" ? "auto" : "ask";
  }

  setPwdModeUI(mode, pending = false) {
    if (!this.pwdMode) return;
    this.pwdMode.dataset.mode = mode;
    this.pwdMode.dataset.pending = pending ? "true" : "false";
    const label = this.pwdMode.querySelector("[data-familiar-pwd-mode-label]");
    if (label) label.textContent = mode;
  }

  // Flip the current Claude conversation between "ask" (prompt per tool) and
  // "auto" (Mac approves tool calls without prompting). Shows the target state
  // with a pending hint until the server confirms, then rolls back on error.
  async togglePermissionMode() {
    const convo = this.conversations.find((c) => c.id === this.currentId);
    if (!convo || convo.mode !== "claude") return;

    const prev = this.permissionModeFor(convo);
    const next = prev === "auto" ? "ask" : "auto";
    this.setPwdModeUI(next, true);
    try {
      await apiCall(`/familiar/conversations/${convo.id}`, "PATCH", { metadata: { permission_mode: next } });
      convo.metadata = Object.assign({}, convo.metadata, { permission_mode: next });
      saveCachedList(this.conversations);
      this.setPwdModeUI(next, false);
    } catch (e) {
      this.setPwdModeUI(prev, false); // server rejected — revert the chip
    }
  }

  renderConvoRow(convo) {
    const li = document.createElement("li");
    li.className = "familiar-convo-row" + (convo.id === this.currentId ? " active" : "");
    li.dataset.conversationId = String(convo.id);

    const unread = this.unreadFor(convo.id);
    const unreadHtml = unread > 0
      ? `<span class="familiar-convo-unread">${unread > 99 ? "99+" : unread}</span>`
      : "";

    // Ambient, and deliberately tiny: which thread briefings land in is a thing
    // you set once and then want to be able to confirm at a glance. A label
    // would put a permanent word next to one row in a list you read constantly.
    const primaryHtml = convo.id === this.primaryId
      ? `<span class="familiar-convo-primary" title="Primary — self-initiated messages land here" aria-label="Primary"></span>`
      : "";
    const mutedHtml = convo.metadata?.muted === true
      ? `<span class="familiar-convo-muted" title="Muted — no notifications, nothing counted as unread" aria-label="Muted">${MUTED_ICON}</span>`
      : "";

    const pick = document.createElement("button");
    pick.type = "button";
    pick.className = "familiar-convo-pick";
    pick.innerHTML = `
      ${convoBadge(convo)}
      <span class="familiar-convo-name">${escapeHtml(convoLabel(convo))}${primaryHtml}${mutedHtml}</span>
      <span class="familiar-convo-time">${relativeTime(convo.last_message_at)}${unreadHtml}</span>
    `;
    pick.addEventListener("click", () => {
      this.switchTo(convo.id);
      this.closeDrawer();
    });

    const menu = document.createElement("button");
    menu.type = "button";
    menu.className = "familiar-convo-menu-btn";
    menu.setAttribute("aria-label", "Conversation options");
    menu.textContent = "⋯";
    menu.addEventListener("click", (e) => {
      e.stopPropagation();
      this.openMenu(convo);
    });

    li.appendChild(pick);
    li.appendChild(menu);
    return li;
  }

  // ---------- drawer / modal ----------

  openDrawer() {
    if (!this.drawer) return;

    // Opening the list is the moment the counts are about to be read, and the
    // only moment the person has any way to act on one. Refetch so the badge
    // on the hamburger and the numbers on the rows are the server's, not
    // whatever this session has accumulated since it started — a count that
    // has drifted is otherwise unclearable, because the row that would clear
    // it is exactly the row that isn't there.
    //
    // Doesn't block the open: the drawer slides in on the cached list and the
    // numbers correct themselves when the fetch lands.
    this.refresh().catch(() => {});
    this.drawer.classList.add("open");
    this.drawer.setAttribute("aria-hidden", "false");
    this.backdrop?.classList.add("open");
    this.backdrop?.setAttribute("aria-hidden", "false");
  }
  closeDrawer() {
    if (!this.drawer) return;
    this.drawer.classList.remove("open");
    this.drawer.setAttribute("aria-hidden", "true");
    this.backdrop?.classList.remove("open");
    this.backdrop?.setAttribute("aria-hidden", "true");
  }

  openNewModal() {
    if (!this.newModal) return;
    this.newForm?.reset();
    // `reset()` restores the markup's selected mode, so re-derive from that
    // rather than assuming the row starts hidden.
    this.syncNewFamiliarRow();
    this.loadWorkspaces();
    if (typeof this.newModal.showModal === "function") this.newModal.showModal();
    else this.newModal.setAttribute("open", "");
  }

  // Only a Familiar thread wears a pet, so the picker follows the mode; only a Mac
  // thread has a working directory, so the directory row follows it the other
  // way. For anyone but the owner the mode input is a hidden `familiar`, which
  // means this leaves the pet row visible and the directory row absent.
  syncNewFamiliarRow() {
    const { mode } = newChoice(document.querySelector("[data-familiar-new-mode]")?.value || "claude");
    const familiarRow = document.querySelector("[data-familiar-new-familiar-row]");
    if (familiarRow) familiarRow.hidden = mode !== "familiar";

    const cwdRow = document.querySelector("[data-familiar-new-cwd-row]");
    if (cwdRow) cwdRow.hidden = !MAC_MODES.includes(mode);

    const adoptRow = document.querySelector("[data-familiar-new-adopt-row]");
    if (adoptRow) adoptRow.hidden = mode !== "claude";
  }

  // The directory list comes from the server's cache of what the Mac last
  // reported, so this resolves whether or not the Mac is awake. Failure is
  // silent on purpose: the field is free text, and an empty datalist costs
  // nothing but typing the path out.
  //
  // Claude and shell threads run on different Macs, each with its own repos,
  // so the list is fetched for the chosen mode and again when it changes.
  async loadWorkspaces() {
    const list = document.querySelector("[data-familiar-workspace-list]");
    const choice = document.querySelector("[data-familiar-new-mode]")?.value || "claude";
    const { mode, machine } = newChoice(choice);
    if (!list || !MAC_MODES.includes(mode) || list.dataset.loaded === choice) return;

    const query = `limit=100&mode=${encodeURIComponent(mode)}` +
      (machine ? `&machine=${encodeURIComponent(machine)}` : "");
    try {
      const data = await apiCall(`/familiar/workspaces?${query}`, "GET");
      list.innerHTML = (data?.paths || [])
        .map((p) => `<option value="${escapeAttr(p)}"></option>`)
        .join("");
      list.dataset.loaded = choice;
    } catch (e) {}
  }

  async handleCreateSubmit(e) {
    e.preventDefault();
    const fd = new FormData(this.newForm);
    const name = (fd.get("name") || "").toString().trim();
    const { mode, machine, permissionMode } = newChoice((fd.get("mode") || "familiar").toString());
    const familiarTheme = (fd.get("familiar_theme") || "").toString();
    const cwd = (fd.get("cwd") || "").toString().trim();
    const adopt = mode === "claude" && fd.get("adopt") === "1";
    try {
      const created = await this.createConversation({
        name,
        mode,
        familiarTheme,
        cwd,
        machine,
        permissionMode,
      });
      this.newModal?.close();
      if (adopt && created) this.handleAdoptOpen(created.id);
      else this.closeDrawer();
    } catch (err) {
      alert(`Couldn't create conversation: ${err.message}`);
    }
  }

  openMenu(convo) {
    this.menuTargetId = convo.id;
    if (this.menuTitle) this.menuTitle.textContent = convoLabel(convo);
    // Familiar threads only — nothing self-initiated is ever sent to a claude or
    // bash thread. Hidden on the one that already holds it rather than shown
    // disabled: there is no unset, so the row would be a button that does
    // nothing, and a dead control reads as something being broken.
    const primaryBtn = document.querySelector("[data-familiar-menu-primary]");
    if (primaryBtn) primaryBtn.hidden = convo.mode !== "familiar" || convo.id === this.primaryId;

    const familiarBtn = document.querySelector("[data-familiar-menu-familiar]");
    if (familiarBtn) familiarBtn.hidden = convo.mode !== "familiar";

    const muteBtn = document.querySelector("[data-familiar-menu-mute]");
    if (muteBtn) muteBtn.textContent = this.isMuted(convo.id) ? "Unmute" : "Mute";
    if (typeof this.menuModal.showModal === "function") this.menuModal.showModal();
    else this.menuModal.setAttribute("open", "");
  }

  // Menu actions no longer use window.prompt/confirm. Every mutation is a
  // slash command — tapping a menu row switches to the target conversation
  // (so the command lands on the right thread), closes the drawer/menu,
  // and drops the pre-typed command into the composer for the user to
  // edit or submit. Rename waits for their new-name text; archive is
  // ready-to-send.
  handleRename() {
    if (this.menuTargetId == null) return;
    const target = this.conversations.find((c) => c.id === this.menuTargetId);
    if (!target) return;
    this.menuModal?.close();
    this.closeDrawer();
    this.switchTo(target.id);
    this.prefillComposer("/rename ", { focus: true });
  }

  // The pet list is server-rendered; this only marks the one already worn so
  // the choice reads as a change from something.
  handleFamiliarOpen() {
    const target = this.conversations.find((c) => c.id === this.menuTargetId);
    if (!target || !this.familiarModal) return;
    this.menuModal?.close();
    this.familiarModal.querySelectorAll("[data-familiar-pick]").forEach((btn) => {
      btn.setAttribute("aria-current", String(btn.dataset.familiarPick === target.familiar_theme));
    });
    if (typeof this.familiarModal.showModal === "function") this.familiarModal.showModal();
    else this.familiarModal.setAttribute("open", "");
  }

  // The PATCH broadcasts the updated thread back, and that broadcast is what
  // repaints the pet when this is the thread on screen.
  async handleFamiliarPick(theme) {
    const id = this.menuTargetId;
    this.familiarModal?.close();
    if (id == null || !theme) return;
    try {
      await this.updateConversation(id, { familiar_theme: theme });
    } catch (err) {
      alert(`Couldn't change Familiar: ${err.message || err}`);
    }
  }

  // Move everything self-initiated here — the morning briefing, a reminder
  // firing, a relay from the other person.
  //
  // Not a slash command like rename and archive. Those two are ABOUT the thread
  // you're in and read naturally as a line in it; this is a preference that
  // spans threads, and typing it into one of them would put a bubble in the
  // wrong place. It also must not switch you: choosing where briefings land is
  // not a request to go and look at that thread.
  async handleMakePrimary() {
    if (this.menuTargetId == null) return;
    const id = this.menuTargetId;
    this.menuModal?.close();

    const previous = this.primaryId;
    this.primaryId = id;
    this.render();

    try {
      await apiCall("/familiar/primary/conversation", "POST", { conversation_id: id });
    } catch (err) {
      this.primaryId = previous;
      this.render();
      alert(`Couldn't set primary: ${err.message || err}`);
    }
  }

  // Not a slash command, for the reason Make primary isn't: it's about how the
  // thread reaches you, not something said in it, and it must not switch you.
  async handleMute() {
    if (this.menuTargetId == null) return;
    const id = this.menuTargetId;
    this.menuModal?.close();

    try {
      await this.updateConversation(id, { metadata: { muted: !this.isMuted(id) } });
      this.onMuteChange(id);
    } catch (err) {
      alert(`Couldn't change mute: ${err.message || err}`);
    }
  }

  handleArchive() {
    if (this.menuTargetId == null) return;
    const targetId = this.menuTargetId;
    this.menuModal?.close();
    // Fire-and-forget — archiveConversation is optimistic (list update
    // + switch happen before the API call resolves), so the drawer
    // feels instant. Don't close the drawer: the user tapped a menu
    // in the drawer; showing the row disappear is the visual receipt.
    this.archiveConversation(targetId);
  }

  // Adopt opens a compact chooser modal (read-only from Mac's session
  // dir). Tapping a row prefills the composer with `/adopt <name>` so the
  // command shows up in the thread as a real bubble — no silent mutation.
  async handleAdoptOpen(targetId) {
    if (!this.adoptModal || !this.claudeSessionsUrl) return;
    if (this.adoptList) this.adoptList.innerHTML = "";
    if (this.adoptHint) this.adoptHint.textContent = "Loading sessions from your Mac…";
    if (typeof this.adoptModal.showModal === "function") this.adoptModal.showModal();
    else this.adoptModal.setAttribute("open", "");

    const url = `${this.claudeSessionsUrl}?conversation_id=${targetId}`;
    try {
      const data = await apiCall(url, "GET");
      const sessions = Array.isArray(data?.sessions) ? data.sessions : [];
      if (!sessions.length) {
        if (this.adoptHint) {
          this.adoptHint.textContent = "No Claude sessions found for this conversation's cwd.";
        }
        return;
      }
      if (this.adoptHint) {
        this.adoptHint.textContent = "Pick a session — I'll prefill `/adopt <name>` so you can send it.";
      }
      sessions.forEach((s) => {
        const li = document.createElement("li");
        li.className = "familiar-adopt-row";
        const displayName = s.name || s.id.slice(0, 8) + "…";
        li.innerHTML = `
          <div class="familiar-adopt-name">${escapeHtml(displayName)}</div>
          <div class="familiar-adopt-meta">${relativeTime(s.mtime)} · ${escapeHtml(s.id.slice(0, 8))}</div>
          <div class="familiar-adopt-preview">${escapeHtml(truncate(s.preview || "", 120))}</div>
        `;
        li.addEventListener("click", () => {
          this.adoptModal?.close();
          this.closeDrawer();
          this.switchTo(targetId);
          // Fall back to id prefix if the session has no user-friendly name.
          const arg = s.name && s.name.trim() ? s.name : s.id.slice(0, 8);
          // Auto-send. `/adopt <name>` posts as a real bubble in the
          // thread (so there's a receipt), and the Mac's switch_session
          // will follow up with a confirmation + last-context bubble.
          this.sendCommand(targetId, `/adopt ${arg}`);
        });
        this.adoptList?.appendChild(li);
      });
    } catch (e) {
      if (this.adoptHint) {
        this.adoptHint.textContent = "Couldn't reach your Mac. Check MacAgent.ping.";
      }
    }
  }

  // ---------- switch ----------

  switchTo(id) {
    if (id == null) return;
    if (id === this.currentId) return;
    this.currentId = Number(id);
    saveCurrentId(this.currentId);
    this.render();
    this.onSwitch?.(this.currentId);
  }
}

// ---------- helpers ----------

function escapeHtml(s) {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function escapeAttr(s) { return escapeHtml(s).replace(/"/g, "&quot;"); }

function truncate(s, n) {
  const str = String(s ?? "");
  return str.length > n ? str.slice(0, n) + "…" : str;
}

// Absolute path → `~/…` when it starts with the current user's home.
// Best-effort — the browser doesn't have HOME, so we assume `/Users/<X>`.
function shortHome(path) {
  if (!path) return "";
  const m = path.match(/^\/Users\/[^\/]+/);
  return m ? path.replace(m[0], "~") : path;
}

// "just now", "3m", "2h", "5d". Nothing longer — the drawer sorts by
// activity so anything older than a week is rare and imprecise-is-fine.
function relativeTime(iso) {
  if (!iso) return "";
  const t = Date.parse(iso);
  if (!t) return "";
  const secs = Math.max(0, Math.floor((Date.now() - t) / 1000));
  if (secs < 60)    return `${secs}s`;
  if (secs < 3600)  return `${Math.floor(secs / 60)}m`;
  if (secs < 86400) return `${Math.floor(secs / 3600)}h`;
  return `${Math.floor(secs / 86400)}d`;
}
