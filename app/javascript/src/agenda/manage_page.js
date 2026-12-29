// The Agenda app's Settings page (agendas/index): browser notifications, a Google calendar's
// Update now, and each calendar's notification switches. Bound to the page's screen whenever it's
// shown (agenda/screens.js), as it can be swapped in without a load.
import { onAgendaScreen } from "./screens";
import { openOutside } from "../pages/familiar/external_links";

onAgendaScreen(".agendas-index-container", (root) => {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";

  root.querySelectorAll("[data-open-outside]").forEach((link) => {
    link.addEventListener("click", (event) => {
      event.preventDefault();
      openOutside(link.href);
    });
  });

  // ---------- Browser push subscription ----------
  const pushPanel = root.querySelector(".agenda-push-status");
  const pushLabel = pushPanel?.querySelector(".agenda-push-status-label");
  const pushBtn   = pushPanel?.querySelector(".agenda-push-status-btn");
  const pushTest  = pushPanel?.querySelector(".agenda-push-test-btn");

  // iOS Safari only exposes Notification/PushManager to installed PWAs —
  // detect the in-browser case so we can prompt the user to install
  // instead of hiding the panel.
  const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) && !window.MSStream;
  const isStandalone = window.matchMedia?.("(display-mode: standalone)").matches || window.navigator.standalone === true;

  function setPushState(state) {
    if (!pushPanel) return;
    pushPanel.dataset.state = state;
    pushPanel.classList.remove("hidden");
    pushTest?.classList.toggle("hidden", state !== "subscribed");
    pushBtn.classList.remove("hidden");
    switch (state) {
      case "subscribed":
        pushLabel.textContent = "Notifications on";
        pushBtn.textContent   = "Turn off";
        pushBtn.disabled      = false;
        break;
      case "unsubscribed":
        pushLabel.textContent = "Notifications off";
        pushBtn.textContent   = "Turn on";
        pushBtn.disabled      = false;
        break;
      case "denied":
        pushLabel.textContent = "Blocked in browser settings";
        pushBtn.textContent   = "Blocked";
        pushBtn.disabled      = true;
        break;
      case "unsupported":
        if (isIOS && !isStandalone) {
          pushLabel.textContent = "Tap Share, then Add to Home Screen, to turn on notifications";
        } else {
          pushLabel.textContent = "Notifications aren't supported in this browser";
        }
        pushBtn.classList.add("hidden");
        pushBtn.disabled = true;
        break;
      default:
        pushLabel.textContent = "…";
        pushBtn.textContent   = "";
        pushBtn.disabled      = true;
    }
  }

  pushTest?.addEventListener("click", async () => {
    const url = pushPanel.dataset.testPushUrl;
    const original = pushTest.textContent;
    pushTest.disabled = true;
    pushTest.textContent = "Sending…";
    try {
      const res = await fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: { "X-CSRF-Token": csrf, "X-Requested-With": "XMLHttpRequest" },
      });
      pushTest.textContent = res.ok ? "Sent! Check your device." : "Couldn't send";
    } catch (_e) {
      pushTest.textContent = "Couldn't send";
    } finally {
      setTimeout(() => {
        pushTest.textContent = original;
        pushTest.disabled = false;
      }, 2500);
    }
  });

  async function refreshPushState() {
    if (!window.AgendaPush) {
      setPushState("unsupported");
      return;
    }
    const status = await window.AgendaPush.check();
    setPushState(status);
  }

  pushBtn?.addEventListener("click", async () => {
    const state = pushPanel.dataset.state;
    pushBtn.disabled = true;
    if (state === "subscribed") {
      await window.AgendaPush.unregister();
    } else {
      // MUST run from this user-gesture handler so the browser shows the
      // permission prompt (it ignores requestPermission calls otherwise).
      const result = await window.AgendaPush.register();
      if (!result.success && result.error === "permission_denied") {
        setPushState("denied");
        return;
      }
    }
    await refreshPushState();
  });

  refreshPushState();

  // "Update now" on a Google calendar. The sync runs in the background, so this only says it's on
  // its way.
  root.addEventListener("click", async (e) => {
    const btn = e.target.closest(".agenda-card-retry[data-resync-url]");
    if (!btn) return;
    btn.disabled = true;
    const original = btn.textContent;
    btn.textContent = "Updating…";
    try {
      const res = await fetch(btn.dataset.resyncUrl, {
        method:      "POST",
        credentials: "same-origin",
        headers:     { "X-CSRF-Token": csrf, "X-Requested-With": "XMLHttpRequest" },
      });
      btn.textContent = res.ok ? "On its way" : "Didn't work";
    } catch (_e) {
      btn.textContent = "Didn't work";
    } finally {
      setTimeout(() => { btn.textContent = original; btn.disabled = false; }, 2000);
    }
  });

  // What the server answered, or null when it didn't take.
  async function save(url, method, body) {
    try {
      const res = await fetch(url, {
        method,
        credentials: "same-origin",
        headers: {
          "Content-Type":     "application/json",
          "Accept":           "application/json",
          "X-CSRF-Token":     csrf,
          "X-Requested-With": "XMLHttpRequest",
        },
        body: JSON.stringify(body),
      });
      return res.ok ? await res.json().catch(() => ({})) : null;
    } catch (_e) {
      return null;
    }
  }

  // Gray until the server has it, and back to how it was if it doesn't take.
  async function saveControl(control, url, method, body, putBack) {
    control.disabled = true;
    const saved = await save(url, method, body);
    control.disabled = false;
    if (saved) return saved;
    putBack();
    window.AgendaToast?.("Couldn't save that. Try again.", "error");
    return null;
  }

  root.addEventListener("change", async (e) => {
    const box = e.target.closest("input[data-notify-attr]");
    const card = box?.closest(".agenda-card[data-notification-url]");
    if (!card) return;
    // Only the one that changed goes, so two quick taps can't undo each other.
    const body = { agenda_notification_setting: { [box.dataset.notifyAttr]: box.checked } };
    const saved = await saveControl(box, card.dataset.notificationUrl, "PATCH", body, () => { box.checked = !box.checked; });
    if (!saved?.summary) return;
    card.querySelector("[data-notify-summary]").textContent = saved.summary;
    const icon = card.querySelector("[data-notify-icon]");
    icon.classList.toggle("fa-bell-slash-o", saved.summary === "Off");
    icon.classList.toggle("fa-bell-o", saved.summary !== "Off");
  });

  const defaultCalendar = root.querySelector("[data-default-calendar]");
  let savedDefault = defaultCalendar?.value;
  defaultCalendar?.addEventListener("change", async () => {
    const id = defaultCalendar.value;
    const saved = await saveControl(defaultCalendar, defaultCalendar.dataset.url, "PATCH", { agenda_preference: { default_agenda_id: id } }, () => {
      defaultCalendar.value = savedDefault;
    });
    if (!saved) return;
    savedDefault = id;
    window.dispatchEvent(new CustomEvent("agenda:default-calendar", { detail: { id: id || null } }));
  });
});
