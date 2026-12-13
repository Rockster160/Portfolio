// The search over Play again on /games, narrowing the tiles as a name, alias
// or tag is typed. Every game is searched, not only the first few shown, and
// nothing goes to the server, so it works offline like the rest of the page.
import { matchesQuery } from "./util";

function boot() {
  const form = document.querySelector("[data-games-search-form]");
  if (!form) return;
  const input = form.querySelector("input[name=q]");
  const tiles = [...document.querySelectorAll("[data-games-search]")];
  const empty = document.querySelector("[data-games-search-empty]");

  function filter() {
    const query = input.value.trim();
    // Until "Show all" is tapped, the games past the first few stay folded
    // away whenever nothing is typed.
    const more = document.querySelector("[data-games-more]");
    tiles.forEach((tile) => {
      const folded = !query && more && tile.hasAttribute("data-games-extra-tile");
      tile.hidden = folded || !matchesQuery(tile.dataset.gamesSearch.split("\n"), query);
    });
    if (more) more.hidden = !!query;
    empty.hidden = !query || tiles.some((tile) => !tile.hidden);
  }

  input.addEventListener("input", filter);
  form.addEventListener("submit", (e) => {
    e.preventDefault();
    input.blur();
  });
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}
