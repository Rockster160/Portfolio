// The Agenda app's Settings page (agendas/index): browser notifications, a Google calendar's
// Resync now, and each calendar's notification switches. Bound to the page's screen whenever it's
// shown (agenda/screens.js), as it can be swapped in without a load.
import { onAgendaScreen } from "./screens";

onAgendaScreen(".agendas-index-container", (root) => {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";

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
        pushBtn.textContent   = "Enable";
        pushBtn.disabled      = false;
        break;
      case "denied":
        pushLabel.textContent = "Blocked in browser settings";
        pushBtn.textContent   = "Blocked";
        pushBtn.disabled      = true;
        break;
      case "unsupported":
        if (isIOS && !isStandalone) {
          pushLabel.textContent = "Tap Share → Add to Home Screen to enable notifications";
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

  // "Retry now" on a Push channel unavailable badge: kicks the server
  // to enqueue a sync (which also re-attempts the watch registration).
  root.addEventListener("click", async (e) => {
    const btn = e.target.closest(".agenda-card-retry[data-resync-url]");
    if (!btn) return;
    btn.disabled = true;
    const original = btn.textContent;
    btn.textContent = "Retrying…";
    try {
      const res = await fetch(btn.dataset.resyncUrl, {
        method:      "POST",
        credentials: "same-origin",
        headers:     { "X-CSRF-Token": csrf, "X-Requested-With": "XMLHttpRequest" },
      });
      btn.textContent = res.ok ? "Queued" : "Failed";
    } catch (_e) {
      btn.textContent = "Failed";
    } finally {
      setTimeout(() => { btn.textContent = original; btn.disabled = false; }, 2000);
    }
  });

  root.addEventListener("change", async (e) => {
    const cb = e.target.closest("input[data-notify-attr]");
    if (!cb) return;
    const card = cb.closest(".agenda-card[data-notification-url]");
    if (!card) return;
    // Send all six toggles together — the server upserts a row keyed on
    // (user, agenda), so we always represent the full state.
    const checkboxes = card.querySelectorAll("input[data-notify-attr]");
    const payload = { agenda_notification_setting: {} };
    checkboxes.forEach((box) => {
      payload.agenda_notification_setting[box.dataset.notifyAttr] = box.checked;
    });
    try {
      await fetch(card.dataset.notificationUrl, {
        method:      "PATCH",
        credentials: "same-origin",
        headers: {
          "Content-Type":     "application/json",
          "Accept":           "application/json",
          "X-CSRF-Token":     csrf,
          "X-Requested-With": "XMLHttpRequest",
        },
        body: JSON.stringify(payload),
      });
    } catch (err) {
      // Network failure — revert the toggle so the visible state matches
      // the server. The user can retry.
      cb.checked = !cb.checked;
      console.error("Couldn't update notification preference:", err);
    }
  });
});
