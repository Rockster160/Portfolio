// The Voice rows in the settings sheet. Each saves the moment it changes: a
// phrase field when it's left, the pause on each step. The control greys out
// until the server answers with what it kept, which is what the field then
// shows (an emptied list comes back as the defaults).

function csrf() {
  return document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
}

function seconds(ms) {
  return `${Math.round(Number(ms) / 10) / 100}s`;
}

export function initVoiceSettings(root, { onSaved } = {}) {
  if (!root) return;

  const url = root.dataset.url;
  const fields = root.querySelectorAll("[data-familiar-voice-kind]");
  const pauseOut = root.querySelector("[data-familiar-voice-pause-value]");
  const steps = root.querySelectorAll("[data-familiar-voice-pause]");

  function show(voice) {
    fields.forEach((field) => {
      const list = voice?.[field.dataset.familiarVoiceKind];
      if (Array.isArray(list)) field.value = list.join(", ");
    });
    if (pauseOut && voice?.pause_ms) {
      pauseOut.dataset.ms = String(voice.pause_ms);
      pauseOut.textContent = seconds(voice.pause_ms);
    }
  }

  async function save(kind, value, controls) {
    controls.forEach((control) => { control.disabled = true; });
    try {
      const response = await fetch(url, {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/json",
          Accept: "application/json",
          "X-CSRF-Token": csrf(),
        },
        body: JSON.stringify({ kind, value }),
      });
      const answer = await response.json();
      if (!response.ok) throw new Error(answer?.message || "Couldn't save that");

      show(answer.voice);
      onSaved?.(answer.voice);
      return answer.voice;
    } catch (error) {
      if (typeof window.addFlashAlert === "function") window.addFlashAlert(error.message);
      return null;
    } finally {
      controls.forEach((control) => { control.disabled = false; });
    }
  }

  fields.forEach((field) => {
    let saved = field.value;
    field.addEventListener("change", async () => {
      const voice = await save(field.dataset.familiarVoiceKind, field.value, [field]);
      if (voice) saved = field.value;
      else field.value = saved;
    });
  });

  steps.forEach((step) => {
    step.addEventListener("click", () => {
      const next = Number(pauseOut?.dataset.ms || 1500) + Number(step.dataset.familiarVoicePause);
      save("pause_ms", next, Array.from(steps));
    });
  });
}
