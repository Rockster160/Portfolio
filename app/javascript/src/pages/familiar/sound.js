// Hearth sounds, played exactly as Arcana sent them. A spell builds a Sound out of
// beep blocks and sends it to one hearth by name (Familiar.sound, or a yell's
// `sound`); the notes arrive here in the shape `beeps` takes,
//   [[milliseconds, hertz, volume, wave], ...]
// with a rest as a note at 0 Hz. No tune lives in this file: what a sound is
// belongs to the spell that plays it.
//
// Honours the pet's own mute (familiar:muted) so the wall tablet's "shush" quiets
// an Arcana sound the same way it quiets the timer alarm; the two share the key.

import { beeps } from "../dashboard/vars";
import { isFamiliarMuted } from "./alarm";

export function playHearthSound(notes) {
  if (isFamiliarMuted()) return;
  if (!Array.isArray(notes) || notes.length === 0) return;

  beeps(notes.filter((note) => Array.isArray(note)));
}
