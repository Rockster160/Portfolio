// The Agenda app keeping itself current, whichever of its pages is showing.
//
// A deploy that changes anything the app shows changes the service worker's version
// (AgendasHelper#sw_cache_version). Asked to look on the way back into the app, coming back
// online, and the socket reconnecting after a deploy, the browser finds the new worker, which
// fetches every page and every asset they name before it takes over. Once it has, this asks it to
// confirm the whole copy is there, then reloads onto it as soon as nobody is using the app.
//
// "Nobody is using it": untouched for a while, nothing open over the page, nothing being typed,
// no change still waiting to reach the server, and online, since a reload with no network never
// lands. On a phone or a Mac, also not in front of someone: reading the calendar is a minute of no
// input, so the app must be in the background. A phone runs nothing in the background, though, so
// opening the app or coming back to it counts too, until the first touch (support/arrival.js). A
// wall tablet is always in front, so the time alone decides there. In the tablet app that same idle
// goes to the app, which installs its own updates only then.

import { initArrival } from "../support/arrival";
import { checkForUpdate, inHearthApp, setIdle } from "../support/hearth_app";

export const IDLE_MS = 5 * 60 * 1000;
export const TABLET_IDLE_MS = 2 * 60 * 1000;
const CHECK_MS = 5000;
const VERIFY_WAIT_MS = 30 * 1000;

// Anything a person does with their hands. Scrolling isn't here: the calendar scrolls itself.
const ACTIVITY = ["pointerdown", "touchstart", "keydown", "wheel", "input"];

export function agendaIdle({ idleFor, idleMs, modalOpen, typing, pendingEdits }) {
  if (modalOpen || typing || pendingEdits > 0) return false;
  return idleFor >= idleMs;
}

// Why an update that's ready doesn't reload yet, or "reload".
export function reloadDecision({ idle, online, watching, tablet, arrived = false }) {
  if (!idle && !arrived) return "in-use";
  if (online === false) return "offline";
  if (arrived) return "reload";
  if (watching && !tablet) return "watching";
  return "reload";
}

function typingNow() {
  const el = document.activeElement;
  return !!el && el !== document.body && el.matches("input, textarea, select, [contenteditable]");
}

// The new worker's answer on whether every page and asset is in its copy.
function verifyReady() {
  const worker = navigator.serviceWorker?.controller;
  if (!worker) return Promise.resolve(false);
  return new Promise((resolve) => {
    const channel = new MessageChannel();
    const done = (ok) => {
      clearTimeout(timer);
      navigator.serviceWorker.removeEventListener("message", heard);
      resolve(ok);
    };
    const heard = (event) => {
      if (event.data?.kind === "verified") done(!!event.data.ok);
    };
    const timer = setTimeout(() => done(false), VERIFY_WAIT_MS);
    channel.port1.onmessage = (event) => done(!!event.data?.ok);
    navigator.serviceWorker.addEventListener("message", heard);
    worker.postMessage({ action: "verify_ready" }, [channel.port2]);
  });
}

if (typeof document !== "undefined") {
  document.addEventListener("DOMContentLoaded", () => {
    if (!document.querySelector("[data-agenda-screen]")) return;

    const tablet = inHearthApp();
    const idleMs = tablet ? TABLET_IDLE_MS : IDLE_MS;
    let lastTouchAt = Date.now();
    let reportedIdle = null;
    const arrival = initArrival();
    // A new worker has taken over; `ready` once it has confirmed its copy is whole.
    let updated = false;
    let ready = false;
    let reloading = false;

    // `idleFor` past `idleMs` asks only whether anything is in the way.
    function idleNow(idleFor = Date.now() - lastTouchAt) {
      return agendaIdle({
        idleFor,
        idleMs,
        modalOpen:    !!document.querySelector(".modal.shown"),
        typing:       typingNow(),
        pendingEdits: window.AgendaMutationQueue?.loadQueue?.()?.length || 0,
      });
    }

    function tick() {
      const idle = idleNow();
      if (tablet && idle !== reportedIdle) {
        reportedIdle = idle;
        setIdle(idle);
      }
      if (!ready || reloading) return;
      const decision = reloadDecision({
        idle,
        online:   navigator.onLine,
        watching: document.visibilityState === "visible" && document.hasFocus(),
        tablet,
        arrived:  arrival.justArrived() && idleNow(Infinity),
      });
      if (decision !== "reload") return;
      reloading = true;
      arrival.noteReload();
      window.location.reload();
    }

    ACTIVITY.forEach((type) => {
      window.addEventListener(type, () => {
        lastTouchAt = Date.now();
        tick();
      }, { capture: true, passive: true });
    });
    setInterval(tick, CHECK_MS);
    tick();

    async function confirmUpdate() {
      if (ready || !(await verifyReady())) return;
      ready = true;
      tick();
    }

    function lookForUpdate() {
      if (tablet) checkForUpdate();
      // A copy that wasn't whole when the worker took over gets asked again.
      if (updated) confirmUpdate();
      navigator.serviceWorker?.getRegistration("/agenda").then((reg) => reg?.update()).catch(() => {});
    }

    if ("serviceWorker" in navigator) {
      // The first worker taking over a page that had none isn't an update: the page is already
      // the newest there is.
      let controlled = !!navigator.serviceWorker.controller;
      navigator.serviceWorker.addEventListener("controllerchange", () => {
        if (!controlled) {
          controlled = true;
          return;
        }
        updated = true;
        confirmUpdate();
      });
    }

    window.Monitor?.subscribe("agenda-update", { connected: lookForUpdate });
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState !== "visible") return;
      tick();
      lookForUpdate();
    });
    window.addEventListener("online", lookForUpdate);
    window.addEventListener("hearth:resume", lookForUpdate);
  });
}
