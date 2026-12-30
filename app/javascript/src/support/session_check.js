// Asks the server whether this page is still signed in, whenever there's reason to doubt it, so no
// page has to look out for that itself.
//
//   * Any request a page makes that's refused (401, a 422 for an old token, or sent to /login),
//     through fetch or XMLHttpRequest.
//   * Coming back to a page that was out of sight for AWAY_MS, or that's known to be signed out.
//   * A page that opened from a service worker's kept copy, or whose worker was refused one.
//
// A refusal alone isn't proof: a save that fails validation is a 422 too. Only the server's answer
// counts, and no answer (offline, a server error) changes nothing.
//
// Only a page drawn for a signed-in person asks (`signed-in-user` in the layouts).

import { isSignedOut, setSignedOut, signInByItself } from "./signed_out";

const CHECK_URL = "/signed_in";
const AWAY_MS = 60_000;
// Refusals keep coming from a page that is signed in but not allowed something.
const ASK_AGAIN_MS = 15_000;

export function initSessionCheck({ now = Date.now } = {}) {
  const realFetch = window.fetch.bind(window);
  let asking = null;
  let answeredAt = null;
  let askingLater = null;
  let hiddenAt = null;

  const drawnForSomeone = () => !!document.querySelector('meta[name="signed-in-user"]:not([data-guest])')?.content;

  async function ask() {
    try {
      const res = await realFetch(CHECK_URL, {
        credentials: "same-origin",
        cache:       "no-store",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok || res.redirected) return;
      const { signed_in: signedIn } = await res.json();
      if (typeof signedIn !== "boolean") return;
      answeredAt = now();
      setSignedOut(!signedIn);
    } catch (_) { /* no answer */ }
  }

  function check() {
    if (!drawnForSomeone()) return Promise.resolve();
    asking ||= ask().finally(() => { asking = null; });
    return asking;
  }

  function doubt() {
    if (isSignedOut() || askingLater) return;
    const wait = answeredAt === null ? 0 : answeredAt + ASK_AGAIN_MS - now();
    if (wait <= 0) {
      check();
      return;
    }
    // The sign-in can lapse just after an answer, and nothing else may be refused for a while.
    askingLater = setTimeout(() => {
      askingLater = null;
      check();
    }, wait);
  }

  const ours = (url) => new URL(url, window.location.href).origin === window.location.origin;
  const isLogin = (url) => new URL(url, window.location.href).pathname === "/login";

  function look(asked, { status, type, redirected, url }) {
    if (!ours(asked)) return;
    const refused = status === 401 || status === 422 || type === "opaqueredirect";
    if (refused || (redirected && isLogin(url))) doubt();
  }

  // Hands back the very promise the page would have had.
  window.fetch = function fetchAndLook(input, options) {
    const answer = realFetch(input, options);
    answer.then((res) => look(typeof input === "string" ? input : (input.url || String(input)), res)).catch(() => {});
    return answer;
  };

  const requests = window.XMLHttpRequest?.prototype;
  if (requests) {
    const realSend = requests.send;
    requests.send = function sendAndLook(...args) {
      this.addEventListener("loadend", () => {
        try {
          const url = this.responseURL;
          if (url) look(url, { status: this.status, redirected: isLogin(url), url });
        } catch (_) { /* only ever looking */ }
      });
      return realSend.apply(this, args);
    };
  }

  document.addEventListener("visibilitychange", async () => {
    if (document.hidden) {
      hiddenAt = now();
      return;
    }
    const away = hiddenAt !== null && now() - hiddenAt >= AWAY_MS;
    hiddenAt = null;
    if (!away && !isSignedOut()) return;
    await check();
    signInByItself();
  });

  // Brought back whole by the back button, sign-in page and all that happened since included.
  window.addEventListener("pageshow", (event) => { if (event.persisted) check(); });

  navigator.serviceWorker?.addEventListener("message", (event) => {
    if (event.data?.kind === "signed_out") check();
  });
  if (navigator.serviceWorker?.controller) {
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", check);
    else check();
  }

  return { check };
}

if (typeof window !== "undefined" && typeof document !== "undefined" && document.addEventListener && window.fetch) {
  initSessionCheck();
}
