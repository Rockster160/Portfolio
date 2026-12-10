// Browsers and password managers offer to fill any field they think they
// recognize: a username on Account, a saved address in a chore's name, the last
// thing typed into a search box. On this site those suggestions cover the
// page's own pickers and drop the wrong text in, so every field is told not to,
// including the ones drawn later by JavaScript. Only a form marked
// data-allow-autofill (signing in and signing up) keeps them.
//
// A field that already names its own `autocomplete` keeps that value. Password
// fields get "new-password", because browsers ignore "off" there and fill the
// saved password anyway; the data-* attributes are the opt-outs 1Password,
// LastPass, Bitwarden and Dashlane each read.
const FIELDS = "input, textarea, select, form";
const NOTHING_TO_FILL = [
  "hidden",
  "submit",
  "button",
  "reset",
  "image",
  "checkbox",
  "radio",
  "file",
  "range",
  "color",
];
const MANAGER_OPT_OUTS = {
  "data-1p-ignore": "true",
  "data-lpignore": "true",
  "data-bwignore": "true",
  "data-form-type": "other",
};

// The attributes that keep a field of this tag and type from being filled, or
// null when there's nothing to fill.
export function autofillOffAttributes(tag, type) {
  tag = tag.toLowerCase();
  type = (type || "").toLowerCase();
  if (tag === "form") return { autocomplete: "off" };
  if (tag === "input" && NOTHING_TO_FILL.includes(type)) return null;

  const autocomplete = type === "password" ? "new-password" : "off";
  return { autocomplete, ...MANAGER_OPT_OUTS };
}

function quiet(field) {
  if (field.closest("[data-allow-autofill]")) return;
  const wanted = autofillOffAttributes(field.tagName, field.getAttribute("type"));
  if (!wanted) return;

  Object.entries(wanted).forEach(([name, value]) => {
    if (!field.hasAttribute(name)) field.setAttribute(name, value);
  });
}

function quietWithin(node) {
  if (node.nodeType !== Node.ELEMENT_NODE) return;
  if (node.matches(FIELDS)) quiet(node);
  node.querySelectorAll(FIELDS).forEach(quiet);
}

if (typeof document !== "undefined") {
  const start = () => {
    quietWithin(document.documentElement);
    new MutationObserver((mutations) => {
      mutations.forEach((mutation) => mutation.addedNodes.forEach(quietWithin));
    }).observe(document.documentElement, { childList: true, subtree: true });
  };

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
}
