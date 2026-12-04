// The search box on the pages and folder screens. It asks the server, so a page
// any number of folders down turns up, and an empty box puts the listing back.
function folderSearchRow(result) {
  const container = document.createElement("div");
  container.className = "list-item-container";

  const link = document.createElement("a");
  link.className = "list-item folder-search-hit";
  link.href = result.url;

  const icon = document.createElement("i");
  icon.className = result.type === "folder" ? "fa fa-folder" : "fa fa-file-text-o";

  const name = document.createElement("span");
  name.className = "item-name";
  name.textContent = result.name;

  link.append(icon, name);
  [result.path, result.snippet].forEach((text) => {
    if (!text) return;

    const line = document.createElement("span");
    line.className = "folder-search-detail";
    line.textContent = text;
    link.append(line);
  });
  container.append(link);
  return container;
}

function setUpFolderSearch(field) {
  const lists = field.closest(".lists");
  const results = lists.querySelector(".folder-search-results");
  const listing = lists.querySelector(".folder-listing");
  let timer;
  let latest = 0;

  const show = (searching) => {
    results.classList.toggle("hidden", !searching);
    listing.classList.toggle("hidden", searching);
  };

  const run = async () => {
    const query = field.value.trim();
    if (query === "") return show(false);

    const ask = ++latest;
    const url = new URL(field.dataset.url, window.location.origin);
    url.searchParams.set("q", query);
    if (field.dataset.within) url.searchParams.set("within", field.dataset.within);

    try {
      const res = await fetch(url, { headers: { Accept: "application/json" }, credentials: "same-origin" });
      if (!res.ok) throw new Error(res.status);

      const data = await res.json();
      if (ask !== latest) return;

      results.replaceChildren(...data.results.map(folderSearchRow));
      if (data.results.length === 0) {
        const empty = document.createElement("div");
        empty.className = "folder-search-empty";
        empty.textContent = "Nothing found";
        results.append(empty);
      }
      show(true);
    } catch (_error) {
      if (ask !== latest) return;

      results.textContent = "Search failed";
      show(true);
    }
  };

  field.addEventListener("input", () => {
    clearTimeout(timer);
    timer = setTimeout(run, 250);
  });
}

document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("input.folder-search").forEach(setUpFolderSearch);
});
