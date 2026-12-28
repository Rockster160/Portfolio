// What's wrong with an add or edit form, said beside the field it's about. Nothing is sent until
// it's right: a save the server turns down has already closed the form and lost what was typed.

const days = (iso) => new Date(`${iso}T12:00:00`).getTime();

// fields: { name, kind, allDay, date, startTime, endDate, endTime, repeats, series }
// `series` is what's picked under Repeats: { freq, by_day, by_month_day, end, until, count,
// interval }. Returns { field, message }, or null when it can be saved.
function formProblem({ name, kind, allDay, date, startTime, endDate, endTime, repeats, series }) {
  if (!String(name || "").trim()) return { field: "name", message: "Give it a name" };
  if (!date) return { field: "date", message: "Pick a day" };
  if (!allDay && !startTime) return { field: "date", message: "Pick a time" };
  if (kind === "event") {
    if (!endDate) return { field: "endDate", message: "Pick the day it ends" };
    if (!allDay && !endTime) return { field: "endDate", message: "Pick the time it ends" };
    if (days(endDate) < days(date)) return { field: "endDate", message: "It ends before it starts" };
    if (!allDay && endDate === date && endTime <= startTime) {
      return { field: "endDate", message: "It ends before it starts" };
    }
  }
  if (!repeats) return null;
  if (series.freq === "weekly" && !series.by_day.length) return { field: "weekly", message: "Pick at least one day" };
  if (series.freq === "monthly" && !series.by_month_day.length) {
    return { field: "monthly", message: "Pick at least one day" };
  }
  if (series.freq === "custom" && !(series.interval > 0)) {
    return { field: "custom", message: "Pick how often" };
  }
  if (series.end === "until") {
    if (!series.until) return { field: "ends", message: "Pick the last day" };
    if (days(series.until) < days(date)) return { field: "ends", message: "The last day is before it starts" };
  }
  if (series.end === "count" && !(series.count > 0)) return { field: "ends", message: "Say how many times" };
  return null;
}

const FIELDS = {
  name:    ".add-name",
  date:    ".add-date",
  endDate: ".add-end-date",
  weekly:  ".add-weekly .wd-chip",
  monthly: ".add-monthly .md-chip",
  custom:  ".add-interval",
  ends:    ".add-end-mode",
};

function clearProblem(form) {
  form.querySelectorAll(".form-problem").forEach((node) => node.remove());
}

function showProblem(form, problem) {
  clearProblem(form);
  const control = form.querySelector(FIELDS[problem.field]);
  const field = control?.closest(".ff");
  if (!field) return;
  const note = document.createElement("p");
  note.className = "form-problem";
  note.setAttribute("role", "alert");
  note.textContent = problem.message;
  field.appendChild(note);
  field.scrollIntoView({ block: "center" });
  control.focus({ preventScroll: true });
}

module.exports = { formProblem, showProblem, clearProblem };
