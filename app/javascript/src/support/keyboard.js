// Whether there's a physical keyboard and a mouse or trackpad, which is what
// decides desktop behavior: Enter sends, a click focuses, fields follow Text
// size. Read live, so an iPad that gains a trackpad keyboard switches over.
export function hasKeyboard(query = "(pointer: fine)") {
  return typeof window.matchMedia === "function" && window.matchMedia(query).matches;
}
