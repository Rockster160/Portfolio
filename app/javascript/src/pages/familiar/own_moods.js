// A look Arcana holds on the person's OWN pet, in their own threads: `Familiar.mood`
// raised with no groups. One with groups is aimed at the hearths those groups
// name (familiar/hearth_omen.js); one with none belongs to no hearth, so it is
// worn here instead, each under its own hold, for as long as it stands.
//
// Its strength decides how much it shows. A low one (under a real mood's) is
// a resting look the pet falls back to between replies: any [[mood:]] still
// wins while it lasts, and the look comes back once the face goes idle.
//
// Off on a hearth, which is the house's pet and not anybody's own.

import { FACE_STRENGTH, strengthOr } from "./face_strength.js";

const HOLD = "own-mood:";

export function initOwnMoods({ hero, hearth }) {
  let held = new Set();

  function setOmens(omens) {
    if (hearth || !Array.isArray(omens)) return;

    const next = new Set();
    omens.forEach((a) => {
      if (!a || a.body || a.dream || !a.faces) return;
      if (Array.isArray(a.groups) && a.groups.length) return;

      const key = HOLD + a.key;
      next.add(key);
      hero?.holdExpression?.(key, a.faces, strengthOr(a.strength, FACE_STRENGTH.omen));
    });
    held.forEach((key) => {
      if (!next.has(key)) hero?.releaseExpression?.(key);
    });
    held = next;
  }

  return { setOmens };
}
