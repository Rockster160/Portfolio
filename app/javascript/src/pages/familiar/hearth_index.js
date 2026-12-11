// The hearth index (/hearth) is a plain server-rendered gallery, not the Familiar
// SPA, so it mounts no socket of its own. One small job it still wants: keep
// each card's pet on the face its hearth is wearing. The page paints it, then
// this follows the live broadcasts so a card is never staler than its hearth.
// A held face (Whisper asleep, an omen's look — see Familiar::HearthFace) wins
// over the mood, and a dream's face over an idle mood, exactly as on the hearth.
//
// Bundled into application.js like every src/ module, so it has to no-op on
// every other page — it boots only when the index grid is on the page.

import { Monitor } from "../dashboard/cells/monitor";
import { faceUrlFor, IDLE_FACE } from "./face_url";
import { FACE_STRENGTH, strengthOr } from "./face_strength";

function boot() {
  const grid = document.querySelector("[data-hearth-index]");
  if (!grid) return;

  // The pet→faces table (keyed by theme, then expression), the same one the SPA
  // reads to warm and swap the hero's face.
  let themes = {};
  try {
    themes = JSON.parse(grid.dataset.familiarThemes || "{}");
  } catch (e) {
    themes = {};
  }

  const cards = new Map(); // conversation id (string) → card wrapper
  grid.querySelectorAll("[data-hearth-card]").forEach((card) => {
    cards.set(String(card.dataset.conversationId), card);
  });

  // ---- opening ---------------------------------------------------------------
  // A hearth can take a moment to arrive, and a plain link gives nothing back in
  // the meantime. A tapped card shows it's opening and the rest step back, so
  // the press reads as taken rather than missed. A modified click opens a tab
  // and leaves this page as it was.
  grid.addEventListener("click", (event) => {
    const link = event.target.closest(".familiar-hearth-card");
    if (!link || event.defaultPrevented) return;
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;

    const card = link.closest("[data-hearth-card]");
    if (grid.classList.contains("is-opening")) {
      event.preventDefault();
      return;
    }
    grid.classList.add("is-opening");
    card?.classList.add("is-opening");
    link.setAttribute("aria-busy", "true");
  });
  // Coming back to this page from the hearth's own back button restores it from
  // the cache exactly as it was left: mid-open.
  window.addEventListener("pageshow", (event) => {
    if (!event.persisted) return;

    grid.classList.remove("is-opening");
    grid.querySelectorAll("[data-hearth-card].is-opening").forEach((card) => card.classList.remove("is-opening"));
    grid.querySelectorAll("[aria-busy]").forEach((link) => link.removeAttribute("aria-busy"));
  });

  const paint = (card) => {
    const pet = card.querySelector("[data-hearth-card-pet]");
    if (!pet) return;

    // The strongest of the held face, the dream's and the mood (face_strength.js).
    const mood = card.dataset.moodExpression || IDLE_FACE;
    let expression = mood;
    let strength = mood === IDLE_FACE ? FACE_STRENGTH.idle : FACE_STRENGTH.mood;
    [
      [card.dataset.dreamExpression, strengthOr(card.dataset.dreamStrength, FACE_STRENGTH.dream)],
      [card.dataset.heldExpression, strengthOr(card.dataset.heldStrength, FACE_STRENGTH.omen)],
    ].forEach(([face, want]) => {
      if (face && want >= strength) {
        expression = face;
        strength = want;
      }
    });
    const url = faceUrlFor(themes[card.dataset.familiarTheme], expression);
    if (url) pet.style.backgroundImage = `url('${url}')`;
  };

  // ---- live face ------------------------------------------------------------
  // Both ride the per-user `familiar` channel and name the conversation they belong
  // to: `familiar_expression` moves the mood (Familiar::ExpressionState), and
  // `hearth_face` the held face (Familiar::HearthFace). A transient overlay
  // ("thinking") is a moment on the hearth itself, not something to mirror here.
  Monitor.subscribe("familiar", {
    received(env) {
      const data = env?.data || {};
      const card = cards.get(String(data.conversation_id));
      if (!card) return;

      if (data.kind === "familiar_expression" && !data.transient) {
        card.dataset.moodExpression = data.expression || "";
      } else if (data.kind === "hearth_face") {
        card.dataset.heldExpression = data.expression || "";
        card.dataset.heldStrength = data.strength ?? "";
        card.dataset.dreamExpression = data.dream || "";
        card.dataset.dreamStrength = data.dream_strength ?? "";
      } else {
        return;
      }
      paint(card);
    },
  });
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}
