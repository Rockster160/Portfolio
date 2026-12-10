// Counts the QR/code page down to its own expiry so the screen never shows a
// credential the server has already stopped accepting, and asks the server
// whether the code has been used so it can be blanked out as soon as it is.
$(document).ready(function() {
  const root = document.querySelector("[data-device-login]");
  if (!root) return;

  const readout = root.querySelector("[data-device-login-countdown]");
  const code = root.querySelector("[data-device-login-code]");
  const statusUrl = root.dataset.statusUrl;
  let remaining = parseInt(root.dataset.secondsRemaining, 10);
  if (isNaN(remaining)) return;

  const POLL_MS = 2000;
  let finished = false;
  let tick = null;
  let poll = null;

  function finish(state) {
    if (finished) return;
    finished = true;
    clearInterval(tick);
    clearTimeout(poll);
    root.classList.add(state);
    readout.textContent = "";
    if (state !== "expired") code.textContent = "––– –––";
  }

  function render() {
    if (finished) return;
    if (remaining <= 0) return finish("expired");

    const minutes = Math.floor(remaining / 60);
    const seconds = String(remaining % 60).padStart(2, "0");
    readout.textContent = "Expires in " + minutes + ":" + seconds;
  }

  function checkStatus() {
    if (finished || !statusUrl) return;

    fetch(statusUrl, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      .then(function(res) { return res.ok ? res.json() : null; })
      .then(function(json) {
        const status = json && json.status;
        if (status === "used" || status === "replaced" || status === "expired") finish(status);
      })
      .catch(function() {})
      .finally(function() {
        if (!finished) poll = setTimeout(checkStatus, POLL_MS);
      });
  }

  render();
  tick = setInterval(function() {
    remaining -= 1;
    render();
  }, 1000);
  poll = setTimeout(checkStatus, POLL_MS);
});
