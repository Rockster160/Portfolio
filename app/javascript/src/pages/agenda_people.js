// A calendar's People page (agenda_people/index). Every change saves the
// moment it's made: the control greys until the server answers, and the
// answer is the list drawn again, which replaces the one on the page.
(function () {
  function csrf() {
    return document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
  }

  function send(method, url, body) {
    return fetch(url, {
      method,
      credentials: "same-origin",
      headers: {
        "Content-Type":     "application/json",
        "Accept":           "text/html",
        "X-CSRF-Token":     csrf(),
        "X-Requested-With": "XMLHttpRequest",
      },
      body: body ? JSON.stringify(body) : undefined,
    });
  }

  function init(page) {
    const baseUrl = page.dataset.peopleUrl;
    const form = page.querySelector("[data-people-add]");

    const swap = (html) => {
      const holder = document.createElement("div");
      holder.innerHTML = html.trim();
      const fresh = holder.querySelector("[data-people-list]");
      const current = page.querySelector("[data-people-list]");
      if (!fresh || !current) return;
      current.replaceWith(fresh);
      if (fresh.dataset.canManage !== "true" && form) form.hidden = true;
    };

    const run = (control, method, url, body) => {
      if (control) control.disabled = true;
      return send(method, url, body)
        .then((res) => res.text().then((html) => ({ ok: res.ok, html })))
        .then(({ ok, html }) => {
          swap(html);
          return ok;
        })
        .catch(() => {
          if (control) control.disabled = false;
          return false;
        });
    };

    form?.addEventListener("submit", (e) => {
      e.preventDefault();
      const data = new FormData(form);
      const button = form.querySelector("button[type=submit]");
      run(button, "POST", baseUrl, {
        address:    data.get("address"),
        permission: data.get("permission"),
      }).then((ok) => {
        button.disabled = false;
        if (ok) form.querySelector("input[name=address]").value = "";
        // What came of adding someone shows beside the form, not at the top
        // of a list that may be off screen.
        const holder = form.querySelector("[data-people-add-notice]");
        const notice = page.querySelector("[data-people-list] [data-people-notice]");
        holder.replaceChildren(...(notice ? [notice] : []));
      });
    });

    page.addEventListener("change", (e) => {
      const select = e.target.closest("[data-people-permission]");
      if (!select) return;
      const row = select.closest("[data-share-id]");
      run(select, "PATCH", `${baseUrl}/${row.dataset.shareId}`, { permission: select.value });
    });

    page.addEventListener("click", (e) => {
      const button = e.target.closest("[data-people-action]");
      if (!button) return;
      if (button.dataset.confirm && !window.confirm(button.dataset.confirm)) return;
      const row = button.closest("[data-share-id]");
      const url = `${baseUrl}/${row.dataset.shareId}`;
      switch (button.dataset.peopleAction) {
        case "resend": run(button, "POST", `${url}/resend`); break;
        case "transfer": run(button, "POST", `${url}/transfer`); break;
        case "testflight": run(button, "POST", `${url}/testflight`); break;
        case "remove": run(button, "DELETE", url); break;
      }
    });
  }

  document.addEventListener("DOMContentLoaded", () => {
    const page = document.querySelector("[data-agenda-people]");
    if (page) init(page);
  });
})();
