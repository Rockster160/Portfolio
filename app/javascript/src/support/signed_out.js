// Whether this device has been signed out behind its back, and signing it back in.
//
// Every page has this. One that opens from a copy kept on the device, or that was left open, shows
// nothing by itself when the sign-in lapses: it goes on working off what it had. The Agenda's sync
// says so when it's refused, and session_check.js asks the server whenever anything else is. `[data-signed-out]` shows only then, `[data-signed-in]` only
// the rest of the time, and a page with no banner of its own gets one here.
//
// Looking signed in when nothing will save is worse than being asked to sign in, so a page that
// finds out goes to sign in by itself, and comes back to where it was. It waits while someone is
// typing or has something open, and tries again when they next come back to it. A wall screen stays
// put: nobody is there to sign in, and what it has is better than a login form. So does a page marked
// `data-keep-open`, whose unsaved work would go with it: it signs in from another tab.
//
// In the iPhone and Mac apps, going to /login has the app sign its web view in again with the
// device's own token, with nothing to type. A second time within RETRY_MS means that token is no
// good either, and the app's own sign-in page is what's left.

import { inHearthApp } from "./hearth_app";

const TRIED_KEY = "signed_out:tried_at";
const RETRY_MS = 10 * 60 * 1000;

let signedOut = false;

const inApp = () => !!window.FamiliarApp?.native();
const onAWall = () => inHearthApp() || !!document.querySelector('[data-kiosk="true"]');

function triedLately() {
  try { return Date.now() - Number(sessionStorage.getItem(TRIED_KEY) || 0) < RETRY_MS; }
  catch (_) { return true; }
}

function noteTried() {
  try { sessionStorage.setItem(TRIED_KEY, String(Date.now())); }
  catch (_) { /* storage disabled */ }
}

const keptOpen = () => !!document.querySelector("[data-keep-open]");

// Boxes someone has typed in or changed, which a page filling in its own fields never touches.
const edited = new Set();

const stillEdited = (box) => box.isConnected && box.offsetParent && !!String(box.value ?? "").trim();

function busy() {
  const el = document.activeElement;
  const typing = !!el && el !== document.body && el.matches("input, textarea, select, [contenteditable]");
  const drafted = [...document.querySelectorAll("textarea")].some((box) => box.offsetParent && box.value.trim());
  return typing || drafted || [...edited].some(stillEdited) ||
    !!document.querySelector(".modal.shown, dialog[open], .chores-modal-backdrop:not(.hidden)");
}

export function isSignedOut() { return signedOut; }

function paint() {
  if (signedOut) addBanner();
  document.documentElement.classList.toggle("is-signed-out", signedOut);
}

function addBanner() {
  if (document.querySelector("[data-signed-out-banner]")) return;
  const banner = document.createElement("div");
  banner.className = "signed-out-banner";
  banner.setAttribute("role", "status");
  banner.setAttribute("data-signed-out", "");
  banner.setAttribute("data-signed-out-banner", "");
  const words = document.createElement("span");
  words.textContent = "Signed out";
  const button = document.createElement("button");
  button.type = "button";
  button.setAttribute("data-sign-in", "");
  button.textContent = "Sign in";
  banner.append(words, button);
  document.body.append(banner);
}

export function setSignedOut(value) {
  if (signedOut === value) return;
  signedOut = value;
  paint();
  window.dispatchEvent(new CustomEvent("signed-out", { detail: { signedOut } }));
  signInByItself();
}

// Once, so someone who comes back from the login page without signing in is left with the banner.
export function signInByItself() {
  if (signedOut && !onAWall() && !keptOpen() && !triedLately() && !busy()) signIn();
}

export function signIn() {
  if (inApp()) {
    if (triedLately()) {
      window.FamiliarApp.call("signOut");
      return;
    }
    noteTried();
    window.location.assign("/login");
    return;
  }
  if (keptOpen()) {
    window.open("/login", "_blank");
    return;
  }
  noteTried();
  const back = window.location.pathname + window.location.search;
  window.location.assign(`/login?return_to=${encodeURIComponent(back)}`);
}

export function signOut() {
  if (inApp()) {
    window.FamiliarApp.call("signOut");
    return;
  }
  const form = document.createElement("form");
  form.method = "post";
  form.action = "/logout";
  const method = document.createElement("input");
  method.type = "hidden";
  method.name = "_method";
  method.value = "delete";
  form.append(method);
  document.body.append(form);
  form.submit();
}

if (typeof window !== "undefined" && typeof document !== "undefined" && document.addEventListener) {
  window.SignedOut = { is: isSignedOut, set: setSignedOut, signIn, signOut };

  navigator.serviceWorker?.addEventListener("message", (event) => {
    if (["shell_synced", "shell_updated"].includes(event.data?.kind)) setSignedOut(false);
  });

  document.addEventListener("input", (event) => {
    if (event.isTrusted && event.target.matches?.("input, textarea, select")) edited.add(event.target);
  }, true);
  document.addEventListener("submit", () => edited.clear(), true);

  document.addEventListener("click", (event) => {
    const button = event.target.closest?.("[data-sign-in], [data-sign-out]");
    if (!button || button.disabled) return;
    event.preventDefault();
    button.disabled = true;
    button.classList.add("is-loading");
    // The app signs out in its own time, and a page that never leaves needs its button back.
    setTimeout(() => {
      button.disabled = false;
      button.classList.remove("is-loading");
    }, 8000);
    if (button.matches("[data-sign-in]")) signIn();
    else signOut();
  });
}
