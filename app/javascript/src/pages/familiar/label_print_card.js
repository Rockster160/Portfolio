// A QR label to print (LabelPrinter::Card): the label drawn as it will come out, Print and
// Cancel under it. The printer is whichever one the Familiar app on this device can reach over
// Bluetooth, so Print follows what the app says about it: greyed into Reconnect while the
// printer can't be found, Print once it can. Printing leaves the card open, since a label is
// often wanted on several things; Cancel, or Done once something has printed, puts it away.
//
// What the card says comes from `message.label_print`, read from the message each time it's
// sent; the count of prints moves when the server repaints it after a print.
import { escapeAttr, escapeHtml } from "./markdown";
import { familiarHandler } from "../../support/familiar_native";

const NOTES = {
  disconnected:  "Turn the label printer on.",
  bluetooth_off: "Turn Bluetooth on to reach the label printer.",
  unauthorized:  "Allow Bluetooth for the Familiar in Settings to reach the label printer.",
  unsupported:   "Update the Familiar app to print from here.",
  browser:       "Open this in the Familiar app to print.",
};

// What the app last said about the printer, shared by every card on the page, and the cards
// to redraw when it changes.
let printer = null;
let lookedOnce = false;
const mounted = new Set();

function bridge(action, args = {}) {
  const handler = familiarHandler();
  if (!handler) return Promise.reject(new Error("browser"));
  return handler.postMessage({ name: "labelPrinter", args: { action, ...args } });
}

function heard(state) {
  printer = state;
  mounted.forEach((repaint) => repaint());
}

// An app build from before it could print answers with "The app doesn't know labelPrinter."
function unreachable(error) {
  const text = String(error?.message || error || "");
  if (text === "browser") return { state: "browser" };
  if (/doesn't know/.test(text)) return { state: "unsupported" };
  return null;
}

function check() {
  bridge("status").then(heard).catch((error) => heard(unreachable(error) || { state: "disconnected" }));
}

function connect() {
  heard({ state: "searching" });
  return bridge("connect").then(heard).catch((error) => {
    heard(unreachable(error) || { state: "disconnected", error: error?.message });
  });
}

window.addEventListener("familiar:label-printer", (event) => heard(event.detail || null));

async function request(method, path) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const res = await fetch(path, {
    method,
    credentials: "same-origin",
    headers:     {
      "Content-Type": "application/json",
      "Accept":       "application/json",
      "X-CSRF-Token": csrfMeta ? csrfMeta.getAttribute("content") : "",
    },
    body: method === "POST" ? "{}" : undefined,
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok || json.ok === false) throw new Error(json.error || `HTTP ${res.status}`);
  return json;
}

function printButton(card, busy) {
  const state = printer?.state;
  if (busy || state === "printing") return { label: "Printing…", disabled: true };
  if (state === "connected") return { label: "Print", colored: true };
  if (state === "searching" || !printer) return { label: "Looking for the printer…", disabled: true };
  if (state === "browser" || state === "unsupported") return { label: "Print", disabled: true };
  return { label: "Reconnect", greyed: true };
}

export function renderLabelPrintCard(bodyEl, message) {
  const card = message.label_print;
  if (!card) {
    bodyEl.textContent = message.body || "";
    return;
  }

  const printed = card.printed > 0 ? `Printed${card.printed > 1 ? ` ×${card.printed}` : ""}` : "";
  const settled = card.closed ? (printed || "Cancelled") : printed;
  const head = `
    <div class="label-print-head">
      <div class="label-print-title">QR label: ${escapeHtml(card.title || "")}</div>
      ${settled ? `<span class="label-print-status">${escapeHtml(settled)}</span>` : ""}
    </div>
  `;

  if (card.superseded) {
    bodyEl.innerHTML = `${head}<div class="label-print-quiet">A newer version is further down.</div>`;
    return;
  }

  const preview = `
    <img class="label-print-preview" src="${escapeAttr(card.preview)}" alt="${escapeAttr(card.title || "QR label")}">
    <a class="label-print-url" href="${escapeAttr(card.href || "")}" target="_blank" rel="noopener noreferrer">${escapeHtml(card.url || "")}</a>
  `;

  if (card.closed) {
    bodyEl.innerHTML = `${head}<details class="label-print-folded"><summary>The label</summary>${preview}</details>`;
    return;
  }

  let busy = false;
  let error = "";

  const paint = () => {
    if (!bodyEl.isConnected) {
      mounted.delete(paint);
      return;
    }
    const print = printButton(card, busy);
    const classes = [
      "conversation-action-btn",
      "label-print-print",
      print.colored ? "conversation-action-btn-colored" : "",
      print.disabled ? "disabled" : "",
      print.greyed ? "label-print-greyed" : "",
    ].join(" ");
    const note = busy ? "" : (NOTES[printer?.state] || "");
    const shown = error || (printer?.state === "disconnected" ? printer.error || "" : "");
    bodyEl.innerHTML = `
      ${head}
      ${preview}
      <div class="conversation-action-buttons label-print-actions">
        <button type="button" class="${classes}" data-label-press="print" ${print.disabled ? "disabled" : ""}>
          <span class="conversation-action-btn-label">${escapeHtml(print.label)}</span>
        </button>
        <button type="button" class="conversation-action-btn" data-label-press="close">
          <span class="conversation-action-btn-label">${card.printed > 0 ? "Done" : "Cancel"}</span>
        </button>
      </div>
      ${note ? `<div class="label-print-note">${escapeHtml(note)}</div>` : ""}
      ${shown ? `<div class="label-print-error">${escapeHtml(shown)}</div>` : ""}
      <div class="label-print-quiet">Reply to this to change it.</div>
    `;

    bodyEl.querySelector('[data-label-press="print"]').addEventListener("click", async () => {
      error = "";
      if (printer?.state !== "connected") {
        connect();
        return;
      }
      busy = true;
      paint();
      try {
        const { job } = await request("GET", `/familiar/label_prints/${encodeURIComponent(card.id)}/job`);
        await bridge("print", { job });
        await request("POST", `/familiar/label_prints/${encodeURIComponent(card.id)}/printed`);
      } catch (e) {
        console.warn("[familiar] label print failed", e);
        error = e.message || "That didn't print. Try again.";
        check();
      }
      busy = false;
      paint();
    });

    bodyEl.querySelector('[data-label-press="close"]').addEventListener("click", async (event) => {
      event.currentTarget.disabled = true;
      try {
        await request("POST", `/familiar/label_prints/${encodeURIComponent(card.id)}/close`);
      } catch (e) {
        error = e.message || "That didn't go through. Try again.";
        paint();
      }
    });
  };

  // A repaint from the server draws the same bubble again, so the earlier drawing's listener
  // goes rather than painting stale counts over the new one.
  if (bodyEl.labelPrintPaint) mounted.delete(bodyEl.labelPrintPaint);
  bodyEl.labelPrintPaint = paint;
  mounted.add(paint);
  paint();

  // The first open card on the page goes looking for the printer by itself, so it's usually
  // ready by the time Print is reached for; after that it's the Reconnect button's job.
  if (!lookedOnce) {
    lookedOnce = true;
    bridge("status").then((state) => {
      heard(state);
      if (state?.state === "disconnected") connect();
    }).catch((e) => heard(unreachable(e) || { state: "disconnected" }));
  }
}
