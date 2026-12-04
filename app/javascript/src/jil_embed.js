// Fills each `[jil:ID]` block the Markdown service left on the page with what
// that task returns. Each one loads on its own, so a slow task holds up only
// its own block.
async function fillJilEmbed(block) {
  block.dataset.jilLoaded = "true";
  try {
    const res = await fetch(block.dataset.jilSrc, {
      headers: { Accept: "application/json" },
      credentials: "same-origin",
    });
    if (!res.ok) throw new Error(res.status);

    const data = await res.json();
    block.innerHTML = data.html;
  } catch (_error) {
    block.classList.add("md-jil-failed");
    block.textContent = "Couldn't load this section.";
  }
}

document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll(".md-jil[data-jil-src]:not([data-jil-loaded])").forEach(fillJilEmbed);
});
