// A standing omen on the hearth, in the pet's own chat bubble. The same
// Familiar::Omens the chat surfaces in the strip (the laundry gate is open, the
// Whisper is hungry) show HERE as a bubble that holds while the condition
// stands. Beside it the pet does its alarm shuffle — the back-and-forth a
// ringing timer does, but SILENT, because a standing condition is noticed, not
// silenced — UNLESS the omen names a face of its own, in which case the pet
// HOLDS that face (the laundry gate's "up to no good" look) through the hero's
// held-state layer, so it reads as a mood that stays until the gate shuts.
//
// Fed the same omen list the strip gets (bootstrap + the :omens broadcast +
// the /familiar/omens refresh). Hearth only: with no bubble element this is a
// no-op, so the caller can wire it on every surface and let it fall away off
// the hearth.
//
// The newest high-priority item of the hearth's list (Familiar::HearthList) is said
// here too, first, until it's checked off. It's a thing to do rather than a
// condition, so the pet says it without the shuffle, and while any high item is
// open the pet holds a surprised face.
//
// An omen with a look and no words (Arcana's `Familiar.mood`) opens no bubble at
// all: the pet just wears it, each under its own hold, while it stands.

import { startOmenFlip, stopOmenFlip } from "./alarm";
import { FACE_STRENGTH, strengthOr } from "./face_strength.js";
import { omenRowText } from "./omen_strip";
import { groupsOverlap, newestListItem } from "./hearth_scope";

const CYCLE_MS = 5000;

// The hold key the hearth omen owns on the hero (see hero.holdExpression). One
// key, re-pointed as the showing omen changes, released when none stands.
const OMEN_HOLD = "hearth-omen";
const HIGH_HOLD = "hearth-list-high";
const HIGH_FACE = "surprised";
const MOOD_HOLD = "hearth-mood:";

// The look an omen asks for, one face per pet (Omen#faces) - a pet
// missing from it keeps to its own feelings. Null when it asks for none.
const lookOf = (omen) => omen?.faces || null;

export function initHearthOmen({ bubble, hero, tags }) {
  if (!bubble) return { setOmens: () => {}, setTags: () => {}, setItems: () => {} };

  // Mutable: the hearth can be repointed at other groups live, and setTags
  // re-filters the omens already in hand against the new set.
  let watched = Array.isArray(tags) ? tags : [];
  let lastOmens = [];
  let listOmen = null;
  let omens = [];
  let cycleTimer = 0;
  let index = 0;
  let moodKeys = new Set();

  function stopCycle() {
    if (cycleTimer) {
      clearInterval(cycleTimer);
      cycleTimer = 0;
    }
  }

  function paint() {
    const omen = omens[index % omens.length];
    // A standing condition that carries an icon (a hungry dog's 🍖) shows the
    // glyph big, read from across the room — the words ride along as the title
    // for anyone up close. Everything else is the sentence, as before.
    const icon = omen?.icon;
    if (icon) {
      bubble.textContent = icon;
      bubble.dataset.icon = "true";
      bubble.title = omenRowText(omen?.body);
    } else {
      bubble.textContent = omenRowText(omen?.body);
      delete bubble.dataset.icon;
      bubble.removeAttribute("title");
    }

    // The pet's face follows whichever omen is showing. One that NAMES a face
    // (the laundry gate's "up to no good" look) HOLDS it steady through the
    // hero's state layer, so it survives a mood broadcast or the idle reset
    // rather than being a transient the next repaint wipes; everything else
    // gets the generic alarm shuffle. Re-evaluated every paint — including each
    // rotation tick — so the face tracks the omen on screen.
    if (omen?.still) {
      stopOmenFlip({ hero });
      hero?.releaseExpression?.(OMEN_HOLD);
    } else if (lookOf(omen)) {
      stopOmenFlip({ hero });
      hero?.holdExpression?.(OMEN_HOLD, lookOf(omen), strengthOr(omen.strength, FACE_STRENGTH.omen));
    } else {
      hero?.releaseExpression?.(OMEN_HOLD);
      startOmenFlip({ hero });
    }
  }

  // The moods standing for this hearth, each held under its own key; one that
  // has gone is let go.
  function holdMoods() {
    const next = new Set();
    lastOmens.forEach((a) => {
      if (!a || a.body || a.dream || !a.faces || !groupsOverlap(a.groups, watched)) return;
      const key = MOOD_HOLD + a.key;
      next.add(key);
      hero?.holdExpression?.(key, a.faces, strengthOr(a.strength, FACE_STRENGTH.omen));
    });
    moodKeys.forEach((key) => {
      if (!next.has(key)) hero?.releaseExpression?.(key);
    });
    moodKeys = next;
  }

  function setOmens(next) {
    if (Array.isArray(next)) lastOmens = next;
    holdMoods();
    // Only the omens aimed at a group this hearth watches. An omen with no
    // groups belongs to no hearth — it still stands in the chat strip, just not
    // out here — so an unrelated condition never lights up the Whisper wall.
    // The same words twice (a hearth-only omen and a loud one saying the same
    // thing) are one bubble, not a rotation between two identical ones. A
    // dream is a want, not a condition - it goes in the thought bubble
    // (familiar/dream.js), never here.
    const seen = new Set(listOmen ? [listOmen.body] : []);
    omens = lastOmens.filter((a) => {
      if (!a || !a.body || a.dream || !groupsOverlap(a.groups, watched)) return false;
      if (seen.has(a.body)) return false;
      seen.add(a.body);
      return true;
    });
    if (listOmen) omens.unshift(listOmen);

    if (omens.length === 0) {
      stopCycle();
      bubble.hidden = true;
      bubble.textContent = "";
      // Nothing stands: drop both the shuffle and any held face so the pet
      // falls back to its mood.
      hero?.releaseExpression?.(OMEN_HOLD);
      stopOmenFlip({ hero });
      return;
    }

    index = 0;
    // paint() drives the pet's face (hold a named face, else the shuffle) as
    // well as the bubble, so there's no separate startOmenFlip here.
    paint();
    bubble.hidden = false;

    // More than one standing at once: rotate through them so none is hidden
    // behind the first. One omen holds steady.
    stopCycle();
    if (omens.length > 1) {
      cycleTimer = window.setInterval(() => {
        index = (index + 1) % omens.length;
        paint();
      }, CYCLE_MS);
    }
  }

  // Repointed at other groups: re-filter the omens already in hand so a
  // newly-watched condition shows (and a no-longer-watched one clears) at once.
  function setTags(next) {
    watched = Array.isArray(next) ? next.map((t) => String(t).toLowerCase()) : [];
    setOmens(lastOmens);
  }

  // The hearth's items changed: say its newest high item, if that's different.
  function setItems(items) {
    const item = newestListItem(items, "high");
    if (item) hero?.holdExpression?.(HIGH_HOLD, HIGH_FACE, FACE_STRENGTH.omen);
    else hero?.releaseExpression?.(HIGH_HOLD);
    const next = item ? { key: `list:${item.id}`, body: item.name, still: true } : null;
    if (next?.key === listOmen?.key && next?.body === listOmen?.body) return;
    listOmen = next;
    setOmens(lastOmens);
  }

  return { setOmens, setTags, setItems };
}
