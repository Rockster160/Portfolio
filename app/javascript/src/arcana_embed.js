// Fills each `[arcana:ID]` block the Markdown service left on the page with what
// that spell returns. Each one loads on its own, so a slow spell holds up only
// its own block.
async function fillArcanaEmbed(block) {
  block.dataset.arcanaLoaded = "true";
  try {
    const res = await fetch(block.dataset.arcanaSrc, {
      headers: { Accept: "application/json" },
      credentials: "same-origin",
    });
    if (!res.ok) throw new Error(res.status);

    const data = await res.json();
    block.innerHTML = data.html;
  } catch (_error) {
    block.classList.add("md-arcana-failed");
    block.textContent = "Couldn't load this section.";
  }
}

document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll(".md-arcana[data-arcana-src]:not([data-arcana-loaded])").forEach(fillArcanaEmbed);
});
