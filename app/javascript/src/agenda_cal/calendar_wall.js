// The calendar on a wall tablet (/calendar) stays open for weeks and is never
// navigated, so it never fetches its own page again. Like the hearth pages, it
// asks which build a fresh page would carry whenever its socket connects (a
// deploy restarts the server) or the screen comes back, and takes a build it
// has never run, once.
//
// It never reloads out from under someone using it. A new build starts the wall
// screens' countdown, which is held until the calendar is idle: untouched for
// IDLE_MS, nothing open over it, and no edit still waiting to reach the server.
// It then reloads only onto a page the server is already serving.
//
// In the Agenda tablet app the same idle is what lets the app install an
// update of itself, which restarts it.
import { checkForUpdate, setIdle } from "../support/hearth_app";
import { initReloadCountdown, updateWanted } from "../pages/familiar/reload_countdown";
import { pageReady } from "../pages/familiar/reload_preflight";

export const IDLE_MS = 2 * 60 * 1000;
const CHECK_MS = 5000;
const CALENDAR_MARKER = '<meta name="calendar-shell" content="ok">';

// Anything a person does with their hands. Scrolling isn't here: the calendar
// scrolls itself to the current time.
const ACTIVITY = ["pointerdown", "touchstart", "keydown", "wheel", "input"];

export function wallIdle({ now, lastTouchAt, modalOpen, pendingEdits, idleMs = IDLE_MS }) {
  if (modalOpen || pendingEdits > 0) return false;
  return now - lastTouchAt >= idleMs;
}

if (typeof document !== "undefined") {
  document.addEventListener("DOMContentLoaded", () => {
    const page = document.querySelector(".agenda-cal-page[data-version-url]");
    if (!page) return;

    let lastTouchAt = Date.now();
    let reportedIdle = null;

    function idleNow() {
      return wallIdle({
        now:          Date.now(),
        lastTouchAt,
        modalOpen:    !!document.querySelector(".modal.shown"),
        pendingEdits: window.AgendaMutationQueue?.loadQueue()?.length || 0,
      });
    }

    function reportIdle() {
      const idle = idleNow();
      if (idle === reportedIdle) return;
      reportedIdle = idle;
      setIdle(idle);
    }

    ACTIVITY.forEach((type) => {
      window.addEventListener(type, () => {
        lastTouchAt = Date.now();
        reportIdle();
      }, { capture: true, passive: true });
    });
    setInterval(reportIdle, CHECK_MS);
    reportIdle();

    const url = new URL(window.location.href);
    if (url.searchParams.has("_bust")) {
      url.searchParams.delete("_bust");
      window.history.replaceState(window.history.state, "", url.toString());
    }

    async function reload() {
      const target = new URL(window.location.href);
      target.searchParams.set("_bust", Date.now().toString(36));
      if (!(await pageReady(target.toString(), fetch, CALENDAR_MARKER))) {
        throw new Error("server not ready");
      }
      window.location.replace(target.toString());
    }

    const countdown = initReloadCountdown({
      el:   document.querySelector("[data-reload-countdown]"),
      reload,
      held: () => !idleNow(),
    });

    async function checkDeploy() {
      const mine = document.querySelector('meta[name="familiar-version"]')?.content;
      if (!mine) return;

      let version = null;
      try {
        const res = await fetch(page.dataset.versionUrl, {
          credentials: "same-origin",
          cache:       "no-store",
          headers:     { Accept: "application/json" },
        });
        if (!res.ok) return;
        version = (await res.json())?.version;
      } catch (_) {
        return;
      }
      if (!version || version === mine) return;

      // A deploy is when a new tablet app is published too; the app checks for
      // one and installs it once the screen is idle.
      checkForUpdate();
      if (updateWanted(version, mine)) countdown.start();
    }

    // A tablet app that missed a release while off this page picks it up from here, without
    // waiting for the next deploy to ask.
    checkForUpdate();

    window.Monitor?.subscribe("calendar-wall", { connected: checkDeploy });
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") checkDeploy();
    });
    window.addEventListener("hearth:resume", checkDeploy);
  });
}
