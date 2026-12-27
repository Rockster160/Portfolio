// Which calendars this device hides, when its owner has it keep its own
// ("Only on this device" in the filter). Kept on the device alone; anywhere
// else, the ones hidden are the person's, the same on every device.

const KEY = "agenda:device_hidden_calendars:v1";

// Stands in the hidden list for events they were asked to on calendars they
// aren't on, which come with no calendar id.
const OTHER = "other";

export function calendarKey(id) {
  const key = String(id ?? "");
  return key === "" || key === "null" || key === "undefined" ? OTHER : key;
}

if (typeof window !== "undefined") window.__agendaCalendarKey = calendarKey;

// null when this device follows the person's own choice.
export function deviceHiddenCalendars() {
  try {
    const kept = JSON.parse(localStorage.getItem(KEY) || "null");
    return Array.isArray(kept) ? kept.map(String) : null;
  } catch (_) {
    return null;
  }
}

export function setDeviceHiddenCalendars(ids) {
  try {
    if (ids) localStorage.setItem(KEY, JSON.stringify(ids.map(String)));
    else localStorage.removeItem(KEY);
  } catch (error) {
    console.error("[agenda] couldn't keep this device's calendars", error);
  }
}
