// Drives the games first-player helpers - turn numbers counted from whoever
// goes first, and the random draw's hops - and prints JSON for
// games_first_player_spec.rb.

const path = require("path");

const F = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "pages", "games", "first_player.js",
));

const cases = {};

// Four seats, the third (index 2) going first: they read 3 4 1 2.
cases.numbers_from_third = [0, 1, 2, 3].map((i) => F.turnNumber(i, 2, 4));
cases.numbers_from_first = [0, 1, 2].map((i) => F.turnNumber(i, 0, 3));

// A random source that always says 0 is the worst case for repeats.
const zero = () => 0;
const gaps = (list) => list.map((hop, i) => hop.delay - (i ? list[i - 1].delay : 0));
const hops = F.pickSteps(4, 3, { steps: 14, random: zero });
cases.hops = {
  count:   hops.length,
  last:    hops.at(-1).index,
  repeats: hops.slice(1).filter((hop, i) => hop.index === hops[i].index).length,
  in_range: hops.every((hop) => hop.index >= 0 && hop.index < 4),
  slowing: gaps(hops).every((gap, i, all) => i === 0 || gap >= all[i - 1]),
};

const two = F.pickSteps(2, 0, { steps: 9 });
cases.two_players = {
  last:    two.at(-1).index,
  repeats: two.slice(1).filter((hop, i) => hop.index === two[i].index).length,
};

cases.one_player = F.pickSteps(1, 0);

// Every seat comes up as the random pick.
const seen = new Set();
for (let i = 0; i < 400; i += 1) seen.add(F.randomIndex(5));
cases.random_seats = [...seen].sort();

console.log(JSON.stringify({ cases }));
