// Whether there's a physical keyboard and a mouse or trackpad, which is what
// decides desktop behavior: Enter sends, a click focuses, fields follow Text
// size. Read live, so an iPad that gains a trackpad keyboard switches over.
//
// The browser's `(pointer: fine)` answers that everywhere but the Mac app,
// whose web view reports the coarse pointer a phone does. The app says it's on
// a Mac instead (`FamiliarNative.mac`), and marks the page `familiar-mac` before it
// draws, which is what the stylesheets use in the same places.
export function hasKeyboard(query = "(pointer: fine)") {
  if (inMacApp()) return true;

  return typeof window.matchMedia === "function" && window.matchMedia(query).matches;
}

// Inside the Mac app, where every click is a mouse or trackpad's.
export function inMacApp() {
  return window.FamiliarNative?.mac === true || window.ListsNative?.mac === true;
}
