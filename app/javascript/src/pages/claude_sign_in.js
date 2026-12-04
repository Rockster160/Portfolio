// Signs Claude on the Mini back in. Opening the page starts a sign-in there, so the only
// steps left are approving it on claude.ai and handing back the code that page shows. A
// pasted code goes straight in: there is nothing else it could be for.
$(document).ready(function() {
  const root = document.querySelector("[data-claude-sign-in]");
  if (!root) return;

  const link = root.querySelector("[data-sign-in-link]");
  const code = root.querySelector("[data-sign-in-code]");
  const finish = root.querySelector("[data-sign-in-finish]");
  const error = root.querySelector("[data-sign-in-error]");
  const restart = root.querySelector("[data-sign-in-restart]");
  let busy = false;

  function show(step) {
    root.querySelectorAll("[data-sign-in-step]").forEach((el) => {
      el.hidden = el.dataset.signInStep !== step;
    });
  }

  function fail(message) {
    error.textContent = message;
    error.hidden = false;
    restart.hidden = false;
  }

  async function post(body) {
    const token = document.querySelector("meta[name='csrf-token']")?.content;
    const res = await fetch(root.dataset.url, {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token },
      body: JSON.stringify(body),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || "The sign-in didn't go through.");
    return data;
  }

  async function start() {
    error.hidden = true;
    restart.hidden = true;
    code.value = "";
    show("starting");
    try {
      const data = await post({ step: "start" });
      link.href = data.url;
      show("approve");
    } catch (e) {
      show(null);
      fail(e.message);
    }
  }

  async function submit() {
    const value = code.value.trim();
    if (busy || !value) return;

    busy = true;
    error.hidden = true;
    show("finishing");
    try {
      await post({ step: "code", code: value });
      show("done");
    } catch (e) {
      // A code that was refused can't be tried again; the sign-in starts over.
      show(null);
      fail(e.message);
    } finally {
      busy = false;
    }
  }

  finish.addEventListener("click", submit);
  code.addEventListener("keydown", (e) => {
    if (e.key === "Enter") submit();
  });
  code.addEventListener("paste", () => setTimeout(submit, 0));
  restart.addEventListener("click", start);

  start();
});
