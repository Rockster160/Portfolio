// The Hearth app: the Android shell the wall tablets run (android/). Inside it,
// pages get `window.HearthApp`, a native object with what a web page can't do
// for itself: storage that survives a power cut, a clock that knows when it
// can't be trusted, Home Assistant on the home network, and the screen.
//
// Everything here works outside the app too, as the plain browser version:
// storage falls back to localStorage, Home Assistant calls answer null, and the
// screen calls do nothing. So a page calls these unconditionally.
//
// Native methods take and return strings; JSON crosses as text. Native news
// arrives as window events named `hearth:<name>` (see onApp):
//   hearth:hass-state      { entity_id, state, attributes, context_id, at }
//   hearth:hass-event      { event_type, data, context_id, at }  a wall button's
//                          press is event_type "hass_button", the data Arcana
//                          gets, which arrives over MQTT, not the websocket
//   hearth:hass-result     { id, ok, error }
//   hearth:hass-connection { connected }
//   hearth:battery         { level, charging }
//   hearth:screen          { on }  Home Assistant turned the screen on or off
//   hearth:command         { name, payload }  any command Home Assistant sent
//   hearth:resume          {}  the app came back to the front
const native = () => globalThis.window?.HearthApp || null;

export const inHearthApp = () => !!native();

function call(name, ...args) {
  const app = native();
  if (!app || typeof app[name] !== "function") return null;
  try {
    return app[name](...args.map((a) => (typeof a === "string" ? a : JSON.stringify(a ?? null))));
  } catch (_) {
    return null;
  }
}

function parsed(text) {
  if (text == null) return null;
  try {
    return JSON.parse(text);
  } catch (_) {
    return null;
  }
}

// { app_version, version_code, device_name, start_url, hass: bool,
// app: "hearth" or "calendar" } or null outside the app.
export function appInfo() {
  return parsed(call("info"));
}

function browserStorage() {
  try {
    return globalThis.window?.localStorage || globalThis.localStorage || null;
  } catch (_) {
    return null;
  }
}

// A Storage-shaped store (getItem/setItem/removeItem) for anything that must
// outlive the page: queued presses above all. In the app every write lands in
// the app's own database before it returns, so a press saved a second before
// the battery died is still there at the next boot. localStorage is written as
// well, and is what the browser version uses; in the app the native copy wins.
export function durableStorage(fallback = browserStorage()) {
  return {
    getItem(key) {
      const kept = inHearthApp() ? call("storeGet", key) : null;
      if (kept != null) return kept;
      try {
        return fallback?.getItem(key) ?? null;
      } catch (_) {
        return null;
      }
    },
    setItem(key, value) {
      if (inHearthApp()) call("storePut", key, String(value));
      try {
        fallback?.setItem(key, value);
      } catch (_) {}
    },
    removeItem(key) {
      if (inHearthApp()) call("storeDelete", key);
      try {
        fallback?.removeItem(key);
      } catch (_) {}
    },
  };
}

// When something happened, as well as this device can tell.
//   at         ISO time from the device clock
//   elapsed_ms how long the device had been on, which no clock change moves
//   boot_id    changes every time the device starts
//   trusted    false when the clock reads earlier than a time it has seen
//              before (a tablet whose battery ran flat boots in the past and
//              may have no internet to correct it)
// The server corrects an untrusted stamp from its own clock and the elapsed
// time (see HearthSync). Outside the app the browser's clock is all there is.
export function deviceClock() {
  const native = parsed(call("clock"));
  if (native) return native;
  return { at: new Date().toISOString(), elapsed_ms: null, boot_id: null, trusted: true };
}

// Calls a Home Assistant service straight on the home network. Answers the
// call's id (its outcome arrives as hearth:hass-result), or null when there's
// no Home Assistant connection to call through.
export function hassCall(domain, service, data = {}) {
  return call("hassCall", domain, service, data);
}

// Which entities' states and which event types this page wants to hear about.
// Each call replaces the last.
export function hassWatch({ entities = [], events = [] } = {}) {
  return call("hassWatch", { entities, events });
}

// The last known state of every watched entity, by entity id.
export function hassStates() {
  return parsed(call("hassStates")) || {};
}

export function hassConnected() {
  return call("hassConnected") === "true";
}

export function onApp(name, handler) {
  const listener = (e) => handler(e.detail || {});
  globalThis.window?.addEventListener(`hearth:${name}`, listener);
  return () => globalThis.window?.removeEventListener(`hearth:${name}`, listener);
}

// Blanks the screen for privacy and turns the backlight down, or brings both
// back. Nothing sleeps: the page and its connections carry on. Outside the app
// the page's own black cover is all there is.
export function setSoftOff(on) {
  return call("softOff", !!on);
}

// Whether anyone is using the screen. The app installs its own updates, and
// reloads for a new build, only while this is true.
export function setIdle(idle) {
  return call("setIdle", !!idle);
}

// The page saw a new deploy; the app checks whether there's a new app too.
export function checkForUpdate() {
  return call("checkForUpdate");
}

// The app's edge panel offers these; a page can open the panel itself.
export function openPanel() {
  return call("openPanel");
}

// Tells the app the screen is idle once nobody has touched it for `ms`, and
// busy again at the next touch. Answers a function that stops it.
export function reportIdleAfter(ms) {
  if (!inHearthApp()) return () => {};
  let timer = null;
  let idle = false;
  const busy = () => {
    if (idle) {
      idle = false;
      setIdle(false);
    }
    clearTimeout(timer);
    timer = setTimeout(() => {
      idle = true;
      setIdle(true);
    }, ms);
  };
  const events = ["pointerdown", "keydown", "wheel"];
  events.forEach((name) => globalThis.window.addEventListener(name, busy, { passive: true }));
  busy();
  return () => {
    clearTimeout(timer);
    events.forEach((name) => globalThis.window.removeEventListener(name, busy));
  };
}
