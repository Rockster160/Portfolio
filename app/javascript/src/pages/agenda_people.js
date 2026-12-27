// A calendar's People page (agenda_people/index). Every change saves the
// moment it's made: the control greys until the server answers, and the
// answer is the list drawn again, which replaces the one on the page.
//
// Who to add is found in their contacts, which come down once and are kept on
// the device, so typing never waits on the network. Picking one sends the
// contact, and anything typed that isn't one is sent as the email or username
// it is. The person shows in the list right away, marked as being added.
import { createPeoplePicker } from "../agenda/people_picker";
import { onAgendaScreen } from "../agenda/screens";

(function () {
  const CONTACTS_KEY = "agenda:contacts:v1";
  let contacts = [];

  function loadContacts() {
    try { contacts = JSON.parse(localStorage.getItem(CONTACTS_KEY) || "[]"); }
    catch (_) { contacts = []; }
    return fetch("/contacts/names", { credentials: "same-origin", headers: { Accept: "application/json" } })
      .then((res) => (res.ok ? res.json() : null))
      .then((fresh) => {
        if (!fresh) return;
        contacts = fresh.map(({ id, name, email }) => ({ id, name, detail: email }));
        localStorage.setItem(CONTACTS_KEY, JSON.stringify(contacts));
      })
      .catch(() => {});
  }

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
    const who = form && createPeoplePicker({
      people:      () => contacts,
      placeholder: "Contact, email or username",
      typed:       "email or username",
      single:      true,
    });
    if (who) {
      form.querySelector("[data-people-who]").appendChild(who.el);
      loadContacts().then(() => who.refresh());
    }

    // A row for someone on their way onto the calendar.
    const addingRow = (name) => {
      const row = document.createElement("div");
      row.className = "panel-row agenda-person-adding";
      const head = document.createElement("div");
      head.className = "panel-row-head";
      const title = document.createElement("span");
      title.className = "panel-row-title";
      title.textContent = name;
      const state = document.createElement("span");
      state.className = "panel-row-detail";
      state.innerHTML = '<i class="fa fa-spinner fa-spin"></i> Adding';
      head.append(title, state);
      row.append(head);
      page.querySelector("[data-people-list] .panel-rows")?.append(row);
      return row;
    };
    const notice = (...nodes) => form.querySelector("[data-people-add-notice]").replaceChildren(...nodes);

    const swap = (html) => {
      const holder = document.createElement("div");
      holder.innerHTML = html.trim();
      const fresh = holder.querySelector("[data-people-list]");
      const current = page.querySelector("[data-people-list]");
      if (!fresh || !current) return;
      current.replaceWith(fresh);
      showShare();
      if (fresh.dataset.canManage !== "true" && form) form.hidden = true;
    };

    const run = (control, method, url, body) => {
      if (control) control.disabled = true;
      control?.classList.add("is-loading");
      return send(method, url, body)
        .then((res) => res.text().then((html) => ({ ok: res.ok, html })))
        .then(({ ok, html }) => {
          swap(html);
          return ok;
        })
        .catch(() => {
          if (control) control.disabled = false;
          control?.classList.remove("is-loading");
          window.addFlashAlert?.("Couldn't reach the server. Try again in a moment.");
          return false;
        });
    };

    // Off the calendar themselves, so there's no list to come back to.
    const leave = (button, url) => {
      button.disabled = true;
      button.classList.add("is-loading");
      send("DELETE", url).then((res) => {
        if (!res.ok) throw new Error(`${res.status}`);
        window.location.assign(button.dataset.url);
      }).catch(() => {
        button.disabled = false;
        button.classList.remove("is-loading");
        window.addFlashAlert?.("Couldn't reach the server. Try again in a moment.");
      });
    };

    const add = (person, permission) => {
      const row = addingRow(person.name || person.address);
      return send("POST", baseUrl, {
        ...(person.id ? { contact_id: person.id } : { address: person.address }),
        permission,
      }).then((res) => res.text().then((html) => {
        if (res.status >= 500) throw new Error(`${res.status}`);
        row.remove();
        // Anyone else still being added stays in the list as it's drawn again.
        const others = Array.from(page.querySelectorAll(".agenda-person-adding"));
        swap(html);
        page.querySelector("[data-people-list] .panel-rows")?.append(...others);
        // What came of adding someone shows beside the form, not at the top
        // of a list that may be off screen.
        const said = page.querySelector("[data-people-list] [data-people-notice]");
        notice(...(said ? [said] : []));
        if (!res.ok) who.set([person]);
      })).catch(() => {
        const state = row.querySelector(".panel-row-detail");
        const again = document.createElement("button");
        again.type = "button";
        again.className = "panel-btn";
        again.textContent = "Try again";
        again.addEventListener("click", () => { row.remove(); add(person, permission); });
        state.replaceChildren("Couldn't reach the server ", again);
      });
    };

    form?.addEventListener("submit", (e) => {
      e.preventDefault();
      const person = who.value()[0];
      if (!person) {
        who.input.focus();
        return;
      }
      notice();
      who.set([]);
      add(person, new FormData(form).get("permission"));
    });

    page.addEventListener("change", (e) => {
      const select = e.target.closest("[data-people-permission]");
      if (!select) return;
      const row = select.closest("[data-share-id]");
      run(select, "PATCH", `${baseUrl}/${row.dataset.shareId}`, { permission: select.value });
    });

    // The sign-up link: copied, or handed to the phone's share sheet where
    // there is one. It's drawn again with the list, so it's looked up on each tap.
    const linkUrl = () => page.querySelector("[data-people-link-url]");
    const showShare = () => {
      const share = page.querySelector("[data-people-link-share]");
      if (share) share.hidden = typeof navigator.share !== "function";
    };
    showShare();

    page.addEventListener("click", (e) => {
      const copy = e.target.closest("[data-people-link-copy]");
      if (!copy) return;
      const input = linkUrl();
      const copied = () => {
        copy.textContent = "Copied ✓";
        setTimeout(() => { copy.textContent = "Copy"; }, 1500);
      };
      if (navigator.clipboard?.writeText) {
        navigator.clipboard.writeText(input.value).then(copied, () => {
          input.select();
          if (document.execCommand("copy")) copied();
        });
      } else {
        input.select();
        if (document.execCommand("copy")) copied();
      }
    });

    page.addEventListener("click", (e) => {
      const share = e.target.closest("[data-people-link-share]");
      if (!share) return;
      const name = page.querySelector("h1")?.textContent.replace(/^People on /, "") || "the calendar";
      navigator.share({ title: `Join ${name}`, url: linkUrl().value }).catch(() => {});
    });

    page.addEventListener("click", (e) => {
      const button = e.target.closest("[data-people-action]");
      if (!button) return;
      if (button.dataset.confirm && !window.confirm(button.dataset.confirm)) return;
      if (button.dataset.peopleAction === "withdraw") {
        run(button, "DELETE", button.dataset.url);
        return;
      }
      if (button.dataset.peopleAction === "link") {
        run(button, "POST", `${baseUrl}/link`);
        return;
      }
      if (button.dataset.peopleAction === "unlink") {
        run(button, "DELETE", `${baseUrl}/link`);
        return;
      }
      const row = button.closest("[data-share-id]");
      const url = `${baseUrl}/${row.dataset.shareId}`;
      switch (button.dataset.peopleAction) {
        case "resend": run(button, "POST", `${url}/resend`); break;
        case "transfer": run(button, "POST", `${url}/transfer`); break;
        case "testflight": run(button, "POST", `${url}/testflight`); break;
        case "remove": run(button, "DELETE", url); break;
        case "leave": leave(button, url); break;
      }
    });
  }

  onAgendaScreen("[data-agenda-people]", init);
})();
