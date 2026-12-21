import consumer from "./../channels/consumer";
import { snapshotGate } from "./snapshot_order";

// The open list's live connection. One list at a time: switching lists in
// place (shell.js) drops the old subscription and opens the new one.
//
// Every broadcast is the whole list as server HTML, diffed into the rows on
// screen by id, so nothing is ever emptied and redrawn.

function norm(s) {
  return (s || "").toLowerCase().trim().replace(/\s+/g, " ");
}

function itemKey(el) {
  const name = norm(el.querySelector(".item-name")?.textContent || "");
  const cat = norm(
    el.querySelector(".list-item-config .category")?.textContent || "",
  );
  return cat + "|" + name;
}

function getOrder(el) {
  const raw = el.getAttribute("data-sort-order");
  let v = Number.parseInt(raw || "0", 10) || 0;

  if (el.classList.contains("list-item-container")) {
    const cb = el.querySelector(".list-item-checkbox");
    if (cb && cb.checked) v += 0.1;
  }

  return v;
}

function sortBucket(bucket) {
  const items = Array.from(
    bucket.querySelectorAll(":scope > .list-item-container"),
  );
  items.sort((a, b) => getOrder(b) - getOrder(a));
  items.forEach((item) => bucket.appendChild(item));
}

function sortTopLevel() {
  const root = document.querySelector(".list-items");
  if (!root) return;

  const kids = Array.from(
    root.querySelectorAll(
      ":scope > .list-item-container, :scope > .list-section-tab",
    ),
  );
  kids.sort((a, b) => getOrder(b) - getOrder(a));
  kids.forEach((kid) => root.appendChild(kid));
}

function reorderAll() {
  sortTopLevel();
  document.querySelectorAll(".section-items").forEach((bucket) => {
    sortBucket(bucket);
  });
}

function upsertSections(incomingSections) {
  Object.keys(incomingSections).forEach((sid) => {
    const inc = incomingSections[sid];
    const curr = document.querySelector(
      '.list-section-tab[data-section-id="' + sid + '"]',
    );

    if (!curr) {
      const root = document.querySelector(".list-items");
      if (root) root.appendChild(inc);
      return;
    }

    const currBucket = curr.querySelector(":scope > .section-items");
    const incBucket = inc.querySelector(":scope > .section-items");

    curr.setAttribute(
      "data-sort-order",
      inc.getAttribute("data-sort-order") || "0",
    );

    const incName = inc.querySelector(".section-header .section-name");
    if (incName) {
      const currName = curr.querySelector(".section-header .section-name");
      if (currName) currName.textContent = incName.textContent;
    }

    const incColor = inc.getAttribute("data-color");
    if (incColor) curr.setAttribute("data-color", incColor);

    if (!currBucket && incBucket) {
      const bucket = document.createElement("div");
      bucket.className = "section-items";
      curr.appendChild(bucket);
    }
  });
}

function parseIncoming(html) {
  const wrap = document.createElement("div");
  wrap.innerHTML = html;

  let root = wrap.querySelector(".list-items");
  if (!root) root = wrap;

  const incomingItems = {};
  const itemNodes = Array.from(root.querySelectorAll(".list-item-container"));
  if (root.classList.contains("list-item-container")) {
    itemNodes.unshift(root);
  }
  itemNodes.forEach((el) => {
    const id = String(el.dataset.itemId || "");
    if (id) incomingItems[id] = el;
  });

  const incomingSections = {};
  const sectionNodes = Array.from(root.querySelectorAll(".list-section-tab"));
  if (root.classList.contains("list-section-tab")) {
    sectionNodes.unshift(root);
  }
  sectionNodes.forEach((el) => {
    const id = String(el.dataset.sectionId || "");
    if (id) incomingSections[id] = el;
  });

  function targetFor(incomingItem) {
    const rootList = document.querySelector(".list-items");
    if (!rootList) return document.body;

    const section = incomingItem.closest(".list-section-tab");
    const sid = section?.dataset.sectionId;
    if (!sid) return rootList;

    const tab = document.querySelector(
      '.list-section-tab[data-section-id="' + sid + '"]',
    );
    if (!tab) return rootList;

    const bucket = tab.querySelector(":scope > .section-items");
    return bucket || rootList;
  }

  return { root, incomingItems, incomingSections, targetFor };
}

function ensureParent(el, targetBucket) {
  if (!targetBucket) return;
  if (el.parentElement !== targetBucket) {
    targetBucket.appendChild(el);
  }
}

function csrfToken() {
  const meta = document.querySelector("meta[name=csrf-token]");
  return meta?.getAttribute("content") || "";
}

function applyWsUpdate(data, dropMissing) {
  if (!data || typeof data.list_html !== "string") return;

  const {
    root: incRoot,
    incomingItems,
    incomingSections,
    targetFor,
  } = parseIncoming(data.list_html);

  if (!incRoot) return;

  const incIds = Object.keys(incomingItems);

  upsertSections(incomingSections);

  // An item added here carries the uuid of its add, and the server's row
  // carries it back, so a placeholder is swapped for its own row even when
  // the name was changed on the way.
  const incomingByClient = {};
  Object.values(incomingItems).forEach((inc) => {
    if (inc.dataset.clientId) incomingByClient[inc.dataset.clientId] = inc;
  });

  // resolve placeholders by client id, then by name/category
  document.querySelectorAll(".item-placeholder").forEach((ph) => {
    const clientMatch =
      ph.dataset.clientId && incomingByClient[ph.dataset.clientId];
    if (clientMatch) {
      const already = document.querySelector(
        '.list-item-container:not(.item-placeholder)[data-item-id="' +
          clientMatch.dataset.itemId +
          '"]',
      );
      if (already) {
        ph.remove();
      } else {
        ensureParent(clientMatch, targetFor(clientMatch));
        ph.replaceWith(clientMatch);
      }
      return;
    }

    const key = itemKey(ph);

    const existing = Array.from(
      document.querySelectorAll(".list-item-container"),
    )
      .filter((el) => !el.classList.contains("item-placeholder"))
      .find((el) => itemKey(el) === key);

    if (existing) {
      ph.remove();
      return;
    }

    let match = null;
    Object.values(incomingItems).some((inc) => {
      if (itemKey(inc) === key) {
        match = inc;
        return true;
      }
      return false;
    });

    if (match) {
      const targetBucket = targetFor(match);
      ensureParent(match, targetBucket);
      ph.replaceWith(match);
    } else if (!ph.classList.contains("item-queued")) {
      ph.remove();
    }
  });

  Object.keys(incomingItems).forEach((id) => {
    const inc = incomingItems[id];
    if (!inc) return;

    const targetBucket = targetFor(inc);
    let curr = document.querySelector(
      '.list-item-container[data-item-id="' + id + '"]',
    );

    if (!curr) {
      const key = itemKey(inc);
      curr =
        Array.from(document.querySelectorAll(".list-item-container"))
          .filter((el) => !el.classList.contains("item-placeholder"))
          .find((el) => itemKey(el) === key) || null;
    }

    if (!curr) {
      ensureParent(inc, targetBucket);
      return;
    }

    const cfg = curr.querySelector(".list-item-config");

    ["important", "locked", "recurring"].forEach((cls) => {
      const has = !!inc.querySelector(".list-item-config ." + cls);
      if (!cfg) return;

      if (has) {
        if (!cfg.querySelector("." + cls)) {
          const div = document.createElement("div");
          div.className = cls;
          cfg.appendChild(div);
        }
      } else {
        cfg.querySelectorAll("." + cls).forEach((el) => el.remove());
      }
    });

    const incCat = inc.querySelector(".list-item-config .category");
    if (incCat && cfg) {
      const currCat = cfg.querySelector(".category");
      if (currCat) currCat.textContent = incCat.textContent;
    }

    curr.setAttribute(
      "data-sort-order",
      inc.getAttribute("data-sort-order") || "0",
    );
    if (inc.dataset.clientId) curr.dataset.clientId = inc.dataset.clientId;

    const incName = inc.querySelector(".item-name");
    const currName = curr.querySelector(".item-name");
    if (incName && currName) {
      currName.innerHTML = incName.innerHTML;
      currName.setAttribute("data-raw", incName.getAttribute("data-raw") || "");
    }

    const incLocked = inc.querySelector(".list-item-config .locked");
    if (!incLocked) {
      const incCb = inc.querySelector(".list-item-checkbox");
      const currCb = curr.querySelector(".list-item-checkbox");
      if (incCb && currCb) currCb.checked = incCb.checked;
    }

    ensureParent(curr, targetBucket);
  });

  // Items gone from the payload were ticked off. Ticked here, they stay
  // drawn checked until the list is drawn again, so the first snapshot after
  // a fresh draw (opening the list, pulling to refresh) takes them away.
  document.querySelectorAll(".list-item-container").forEach((el) => {
    const locked = el.querySelector(".list-item-config .locked");
    if (locked) return;

    const id = el.dataset.itemId;
    if (!id || el.classList.contains("item-placeholder")) return;
    if (incIds.includes(String(id))) return;

    if (dropMissing) {
      el.remove();
      return;
    }
    const cb = el.querySelector("input[type=checkbox]");
    if (cb) cb.checked = true;
  });

  if (typeof clearRemovedItems === "function") {
    clearRemovedItems();
  }

  if (typeof setImportantItems === "function") {
    setImportantItems();
  }

  if (!window.__listReorderPending) reorderAll();

  // let drag/drop bindings reattach without duplicating state
  document.dispatchEvent(new Event("lists:rebind"));
}

let subscription = null;
let connectedListId = null;
let pendingWsData = null;
let freshlyDrawn = false;

function currentListId() {
  return document
    .querySelector(".list-container")
    ?.getAttribute("data-list-id");
}

function setLiveState(state) {
  document.dispatchEvent(
    new CustomEvent("lists:live", {
      detail: { state: state, listId: connectedListId },
    }),
  );
}

export function disconnect() {
  if (subscription) {
    subscription.unsubscribe();
    subscription = null;
  }
  connectedListId = null;
  pendingWsData = null;
  window.__listWsConnected = false;
  window.listWS = null;
}

export function isConnected(listId) {
  return (
    !!subscription &&
    window.__listWsConnected &&
    String(connectedListId) === String(listId)
  );
}

export function connect(listId) {
  if (!listId) return;
  freshlyDrawn = true;
  if (subscription && String(connectedListId) === String(listId)) return;

  disconnect();
  connectedListId = String(listId);
  let fresh = snapshotGate();
  setLiveState("connecting");

  subscription = consumer.subscriptions.create(
    { channel: "ListHtmlChannel", channel_id: "list_" + listId },
    {
      connected() {
        window.__listWsConnected = true;
        // Reconnecting re-fetches the list below, so the high-water mark from
        // the old connection would swallow the first snapshot after it.
        fresh = snapshotGate();
        setLiveState("connected");
        document.dispatchEvent(new Event("lists:process-queue"));

        const url = "/lists/" + listId + "/receive_update";
        const refreshList = (attempt) => {
          fetch(url, {
            method: "POST",
            credentials: "same-origin",
            headers: {
              "X-CSRF-Token": csrfToken(),
              "X-Requested-With": "XMLHttpRequest",
              Accept: "text/javascript, application/json, text/html, */*",
              "Content-Type": "application/json",
            },
            body: "{}",
          })
            .then((resp) => {
              if (resp.ok) return;
              if (attempt < 3) {
                setTimeout(() => refreshList(attempt + 1), 2000 * attempt);
              } else {
                setLiveState("offline");
              }
            })
            .catch(() => {
              if (attempt < 3) {
                setTimeout(() => refreshList(attempt + 1), 2000 * attempt);
              } else {
                setLiveState("offline");
              }
            });
        };
        refreshList(1);
      },

      rejected() {
        setLiveState("offline");
      },

      disconnected() {
        window.__listWsConnected = false;
        setLiveState("offline");
      },

      received(data) {
        if (!data || typeof data.list_html !== "string") return;
        if (String(currentListId()) !== String(listId)) return;
        if (!fresh(data.timestamp)) return;

        // Defer DOM updates while a drag is in progress to avoid
        // corrupting jQuery UI Sortable state (which causes items
        // to freeze with position:absolute styling).
        if (window.__listDragging) {
          pendingWsData = data;
          return;
        }

        applySnapshot(data);
      },
    },
  );
  window.listWS = subscription;
}

// Draws a snapshot, then tells the shell the list is current as of it, which
// keeps the copy and lays any changes still waiting back over it.
function applySnapshot(data) {
  applyWsUpdate(data, freshlyDrawn);
  freshlyDrawn = false;
  document.dispatchEvent(
    new CustomEvent("lists:snapshot", {
      detail: { listId: connectedListId, version: data.version },
    }),
  );
}

// Replay deferred WebSocket data after a drag completes
document.addEventListener("lists:ws-replay", function () {
  if (!pendingWsData) return;
  const data = pendingWsData;
  pendingWsData = null;
  applySnapshot(data);
});

window.ListsLive = { connect, disconnect, isConnected };
