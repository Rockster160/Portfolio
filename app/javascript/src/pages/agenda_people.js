// A calendar's People page (agenda_people/index). Every change saves the
// moment it's made: the control greys until the server answers, and the
// answer is the list drawn again, which replaces the one on the page.
//
// Who to add is the shared search box (summons_search) over their contacts:
// picking one sends the contact, and anything typed that isn't one is sent as
// the email or username it is.
import { createSearchPicker } from "../summons_search";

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
    const who = form && createSearchPicker({
      config: {
        query:       "contacts",
        detail:      "{email}",
        free_text:   true,
        placeholder: "Search contacts, or type an email or username",
      },
    });
    if (who) form.querySelector("[data-people-who]").appendChild(who);

    // The pick, or what's typed and wasn't picked.
    const chosen = () => {
      const pick = who.searchPicker.value();
      if (pick?.id != null) return { contact_id: pick.id };
      const typed = pick?.title || who.querySelector(".psearch-input").value;
      return typed.trim() ? { address: typed.trim() } : null;
    };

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
      const person = chosen();
      if (!person) return;
      run(button, "POST", baseUrl, {
        ...person,
        permission: data.get("permission"),
      }).then((ok) => {
        button.disabled = false;
        if (ok) {
          who.searchPicker.setValue(null);
          who.querySelector(".psearch-input").value = "";
        }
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
      if (button.dataset.peopleAction === "withdraw") {
        run(button, "DELETE", button.dataset.url);
        return;
      }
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
