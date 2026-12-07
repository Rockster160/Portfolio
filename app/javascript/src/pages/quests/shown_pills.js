// The Shown / Hidden pills on the rotation and monitor forms: a hidden card,
// like a hidden quest, is only drawn while editing.
export function bindShownPills(group) {
  const set = (hidden) => {
    group.querySelectorAll(".pill").forEach(pill => {
      pill.classList.toggle("active", (pill.dataset.value === "hidden") === hidden);
    });
  };
  group.addEventListener("click", (e) => {
    const pill = e.target.closest(".pill");
    if (pill) set(pill.dataset.value === "hidden");
  });
  return {
    set,
    hidden: () => group.querySelector(".pill.active")?.dataset.value === "hidden",
  };
}
