// Drives the "is anyone looking" check that gates marking a thread read, and
// prints what it answered, as JSON for familiar_looking_spec.rb.
const listeners = {};
const page = { inApp: false, visible: "visible", focused: true };

globalThis.document = {
  get visibilityState() {
    return page.visible;
  },
  hasFocus: () => page.focused,
  documentElement: {
    classList: { contains: (name) => name === "familiar-native" && page.inApp },
  },
};
globalThis.window = {
  addEventListener: (name, fn) => {
    listeners[name] = fn;
  },
};

const { beingLookedAt, watchLooking } = await import(
  "../../app/javascript/src/pages/familiar/looking.js"
);

let backs = 0;
watchLooking(() => backs++);
const out = {};

out.browser_focused = beingLookedAt();
page.focused = false;
out.browser_behind = beingLookedAt();
listeners.focus();
out.browser_focus_calls_back = backs;

page.inApp = true;
out.app_never_said = beingLookedAt();
listeners["familiar:active"]({ detail: { active: false } });
out.app_behind = beingLookedAt();
out.app_behind_calls_back = backs;
listeners["familiar:active"]({ detail: { active: true } });
out.app_front = beingLookedAt();
out.app_front_calls_back = backs;

page.visible = "hidden";
out.app_hidden = beingLookedAt();

console.log(JSON.stringify(out));
