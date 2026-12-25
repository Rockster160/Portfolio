// Who goes first, without changing where anyone sits: the list stays in turn
// order and play starts partway round it.

// Where a seat comes in the turn order when `first` starts: 1 for whoever
// goes first, wrapping round the table after the last seat.
export function turnNumber(index, first, count) {
  if (!count) return index + 1;
  return ((index - first + count) % count) + 1;
}

// An even pick from 0 to count - 1, from the browser's crypto source as the
// /random page draws.
export function randomIndex(count) {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return Math.floor((buf[0] / 4294967296) * count);
}

// The /random page's draw: the highlight hops from seat to seat, slowing as
// it goes, and stops on `landing`. Each hop is { index, delay }, `delay`
// counted in ms from the first. The gaps follow the same cubic curve the
// /random page uses, so it eases out the same way. No hop repeats the seat
// before it, so every step visibly moves.
export function pickSteps(count, landing, { steps = 14, random = randomIndex } = {}) {
  if (count < 2) return [{ index: 0, delay: 0 }];
  const curve = (t) => 3 * (1 - t) ** 2 * t * 0.2 + 3 * (1 - t) * t ** 2 * 0.5 + t ** 3;
  // Built back from the landing seat, so each hop only has to differ from the
  // one after it.
  const seats = [landing];
  while (seats.length < steps) {
    const after = seats[0];
    const pick = random(count - 1);
    seats.unshift(pick >= after ? pick + 1 : pick);
  }
  let delay = 0;
  return seats.map((index, i) => {
    delay += Math.round(curve(i / steps) * 260) + 40;
    return { index, delay };
  });
}
