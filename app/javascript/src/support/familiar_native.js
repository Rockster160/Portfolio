// The Familiar app's message handler, or null outside the app.
export function familiarHandler() {
  if (!window.FamiliarNative) return null;

  return window.webkit?.messageHandlers?.familiar || null;
}
