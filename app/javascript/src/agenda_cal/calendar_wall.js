// The calendar on a wall tablet (/calendar) stays open for weeks and is never
// navigated, so it never fetches its own page again. Like the hearth pages, it
// asks which build a fresh page would carry whenever its socket connects (a
// deploy restarts the server) or the screen comes back, and reloads into that
// build when it differs from its own. Once per version per tab, so a reload
// that still lands on the old page can't loop.
//
// In the Calendar tablet app it also says when nobody has touched the screen
// for a while, which is when the app installs an update of itself.
import { checkForUpdate, reportIdleAfter } from "../support/hearth_app";

(function () {
  const RELOADED_KEY = "calendar-wall-reloaded-for";
  const IDLE_AFTER = 2 * 60 * 1000;

  function page() {
    return document.querySelector(".agenda-cal-page[data-version-url]");
  }

  async function reloadIfDeployed() {
    const el = page();
    const mine = document.querySelector('meta[name="familiar-version"]')?.content;
    if (!el || !mine) return;

    let version = null;
    try {
      const res = await fetch(el.dataset.versionUrl, {
        credentials: "same-origin",
        cache: "no-store",
        headers: { Accept: "application/json" },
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
    if (sessionStorage.getItem(RELOADED_KEY) === version) return;
    sessionStorage.setItem(RELOADED_KEY, version);
    const url = new URL(window.location.href);
    url.searchParams.set("_bust", String(Date.now()));
    window.location.replace(url.toString());
  }

  function stripBuster() {
    const url = new URL(window.location.href);
    if (!url.searchParams.has("_bust")) return;
    url.searchParams.delete("_bust");
    window.history.replaceState(window.history.state, "", url.toString());
  }

  document.addEventListener("DOMContentLoaded", () => {
    if (!page()) return;
    stripBuster();
    reportIdleAfter(IDLE_AFTER);
    window.Monitor?.subscribe("calendar-wall", { connected: reloadIfDeployed });
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") reloadIfDeployed();
    });
    window.addEventListener("hearth:resume", reloadIfDeployed);
  });
})();
