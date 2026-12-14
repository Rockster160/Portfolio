// Whether someone could be reading this page right now, which is what marking
// a thread read needs. Visible isn't enough on its own: a Mac window sitting
// behind other apps is still visible, and marking from it clears the phone's
// notifications the moment they land.
//
// In a browser, the window having focus answers it. Inside the apps the web
// view's own focus follows the keyboard rather than the window, so the app
// says when it comes to the front or goes behind (`familiar:active`). An app
// that has never said is taken to be in front.
let appInFront = true;

function inApp() {
  return document.documentElement?.classList?.contains("familiar-native") === true;
}

export function beingLookedAt() {
  if (document.visibilityState !== "visible") return false;
  if (inApp()) return appInFront;
  return typeof document.hasFocus === "function" ? document.hasFocus() : true;
}

// `onBack` runs whenever the page comes back in front, so what arrived while
// it was behind is marked then instead.
export function watchLooking(onBack) {
  window.addEventListener("familiar:active", (event) => {
    appInFront = event.detail?.active !== false;
    if (appInFront) onBack();
  });
  window.addEventListener("focus", () => onBack());
}
