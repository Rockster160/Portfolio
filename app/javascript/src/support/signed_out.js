// Whether this device has been signed out behind its back, and signing it back in.
//
// The Agenda and Familiar open from copies kept on the device, so a lapsed sign-in shows nothing by
// itself: the pages go on working off what they had. Their service workers say so when a page is
// refused (`signed_out`), and so does the Agenda's sync. `[data-signed-out]` shows only then,
// `[data-signed-in]` only the rest of the time.
//
// Looking signed in when nothing will save is worse than being asked to sign in, so a page that
// finds out goes to sign in by itself, and comes back to where it was. It waits while someone is
// typing or has something open, and tries again when they next come back to it. A wall screen stays
// put: nobody is there to sign in, and what it has is better than a login form.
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

function busy() {
  const el = document.activeElement;
  const typing = !!el && el !== document.body && el.matches("input, textarea, select, [contenteditable]");
  const drafted = [...document.querySelectorAll("textarea")].some((box) => box.offsetParent && box.value.trim());
  return typing || drafted || !!document.querySelector(".modal.shown, dialog[open]");
}

export function isSignedOut() { return signedOut; }

function paint() {
  document.documentElement.classList.toggle("is-signed-out", signedOut);
}

export function setSignedOut(value) {
  if (signedOut === value) return;
  signedOut = value;
  paint();
  window.dispatchEvent(new CustomEvent("signed-out", { detail: { signedOut } }));
  signInByItself();
}

// Once, so someone who comes back from the login page without signing in is left with the banner.
function signInByItself() {
  if (signedOut && !onAWall() && !triedLately() && !busy()) signIn();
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
    if (event.data?.kind === "signed_out") setSignedOut(true);
    if (["shell_synced", "shell_updated"].includes(event.data?.kind)) setSignedOut(false);
  });

  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) signInByItself();
  });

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
