// The video player: opens inside `host`, on the page, so what's around it can
// still be read and tapped while it plays. A link no site can play in a frame
// opens in its own tab instead.

import { parseVideo } from "./video";
import { escapeHtml, escapeAttr } from "../familiar/markdown";

export function createPlayer(host, { onChange } = {}) {
  let playing = null;

  function close() {
    if (!playing) return;
    playing = null;
    // Emptying the host is what stops the sound.
    host.replaceChildren();
    host.classList.add("hidden");
    onChange?.(false);
  }

  function open({ video, title }) {
    const parsed = parseVideo(video);
    if (!parsed) return;
    if (parsed.kind === "link") {
      window.open(parsed.link, "_blank", "noopener");
      return;
    }
    if (playing === parsed.src) { host.scrollIntoView({ block: "nearest" }); return; }
    playing = parsed.src;
    // YouTube refuses to play in a frame that doesn't say which site it's on.
    const screen = (
      parsed.kind === "file"
        ? `<video src="${escapeAttr(parsed.src)}" controls autoplay playsinline></video>`
        : `<iframe src="${escapeAttr(parsed.src)}" title="${escapeAttr(title)}"
             referrerpolicy="strict-origin-when-cross-origin"
             allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe>`
    );
    host.innerHTML = `
      <div class="wp-player-bar">
        <span class="wp-player-title">${escapeHtml(title)}</span>
        <a class="wp-player-link" href="${escapeAttr(parsed.link)}" target="_blank" rel="noopener"
           title="Open in ${escapeAttr(parsed.site)}">Open</a>
        <button type="button" class="wp-player-close" data-player-close aria-label="Close video">×</button>
      </div>
      <div class="wp-player-screen">${screen}</div>`;
    host.classList.remove("hidden");
    onChange?.(true);
  }

  host.addEventListener("click", e => {
    if (e.target.closest("[data-player-close]")) close();
  });

  return { open, close, get isOpen() { return !!playing; } };
}
