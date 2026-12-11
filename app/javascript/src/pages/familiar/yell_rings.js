// A REPEATING yell (Familiar::HearthYell, `repeat`) plays its sound over and over
// for as long as it stands, which is until somebody taps the pet or it is
// resolved. Unlike a yell's one-off sound it rings on whichever screen shows
// it, from the moment it shows, so a hearth reloaded mid-yell picks the cry back
// up rather than shouting in silence.
//
// `sync` is handed the hearth's whole list of yells every time it changes:
// each standing repeater rings, each one that left stops.

const MIN_GAP_MS = 1000;

function soundLength(notes) {
  return (notes || []).reduce((sum, note) => sum + (Number(note?.[0]) || 0), 0);
}

export function initYellRings({
  play, every = (fn, ms) => window.setInterval(fn, ms), cancel = (id) => window.clearInterval(id),
}) {
  const ringing = new Map();

  function sync(yells) {
    const standing = new Set();
    (yells || []).filter((y) => y?.repeat && Array.isArray(y.sound) && y.sound.length).forEach((y) => {
      const id = `${y.key}:${y.raised_at}`;
      standing.add(id);
      if (ringing.has(id)) return;
      play(y.sound);
      ringing.set(id, every(() => play(y.sound), Math.max(soundLength(y.sound), MIN_GAP_MS)));
    });
    ringing.forEach((handle, id) => {
      if (standing.has(id)) return;
      cancel(handle);
      ringing.delete(id);
    });
  }

  return {
    sync,
    stop: () => sync([]),
    ringing: () => Array.from(ringing.keys()),
  };
}
