import { Time } from "./_time";
import { Text } from "../_text";
import { Monitor } from "./monitor";
import { dash_colors } from "../vars";
import { snapshotGate } from "../../../lists/snapshot_order";

(function () {
  var cell = undefined;
  const cell_width = 32;
  const half_width = 16;
  const birthDateMs = 1760432400000; // October 14, 2025 at 3am Denver (MDT = UTC-6)

  const buttonMonitors = [
    "whisper-btn-home-toggle",
    "whisper-btn-quiet",
    "whisper-btn-fed",
    "whisper-btn-nap-toggle",
    // "whisper-btn-sleep",
  ];

  function calculateAge() {
    const birth = new Date(birthDateMs);
    const now = Time.now();

    let totalMonths =
      (now.getFullYear() - birth.getFullYear()) * 12 +
      (now.getMonth() - birth.getMonth());
    const birthTimeOfDay = birth.getHours() * 60 + birth.getMinutes();
    const nowTimeOfDay = now.getHours() * 60 + now.getMinutes();
    if (
      now.getDate() < birth.getDate() ||
      (now.getDate() === birth.getDate() && nowTimeOfDay < birthTimeOfDay)
    ) {
      totalMonths--;
    }

    const years = Math.floor(totalMonths / 12);
    const months = totalMonths % 12;
    const weeks = Math.floor((now - birth) / (7 * 24 * 60 * 60 * 1000));

    let ageStr;
    if (years < 1) {
      // Before 1 year: show months (total weeks)
      ageStr = `${totalMonths}m (${weeks}w)`;
    } else if (years < 2) {
      // 1-2 years: show years (total months)
      ageStr = `${years}y (${totalMonths}m)`;
    } else {
      // 2+ years: show years and remainder months
      ageStr = months === 0 ? `${years}y` : `${years}y ${months}m`;
    }

    return ageStr;
  }

  function formatRemaining(seconds) {
    if (seconds > 0 && seconds <= 60) {
      return `:${Math.ceil(seconds)}s`;
    }

    const abs = Math.abs(seconds);
    const m = seconds < 0 ? Math.floor(abs / 60) : Math.ceil(abs / 60);
    const sign = seconds < 0 && m !== 0 ? "-" : "";

    return `${sign}${m}m`;
  }

  function renderTimerBar(timerData) {
    if (!timerData) return " ".repeat(half_width);

    const nowSec = Math.floor(Time.msSinceEpoch() / 1000);
    const last = timerData.last || nowSec;
    const next = timerData.next || nowSec;

    const totalDuration = next - last;
    const remaining = next - nowSec;

    // Progress goes from 1 (full) to 0 (empty) as time elapses
    const progress =
      totalDuration > 0 ? Math.max(remaining / totalDuration, 0) : 0;
    const isOverdue = remaining <= 0;

    const label = timerData.label || timerData.key || "";
    const timeStr = formatRemaining(remaining);

    const barWidth = half_width - 2;
    const textContent = Text.justify(
      barWidth,
      " " + Text.trunc(label.toUpperCase(), barWidth - timeStr.length - 2),
      timeStr + " ",
    );

    const fillCells = Math.round(barWidth * progress);
    const filled = Text.bgColor(
      dash_colors.green,
      textContent.slice(0, fillCells),
    );
    const empty = Text.bgColor(
      isOverdue ? dash_colors.red : dash_colors.darkgrey,
      textContent.slice(fillCells),
    );

    return " " + filled + empty;
  }

  function renderButtonLine(idx, btnData, timerData) {
    const num = idx + 1;
    let leftSide = "";

    if (btnData && btnData.text) {
      const numStr = Text.color(dash_colors.grey, `${num}.`);
      const mainText = `${numStr} ${btnData.text}`;
      const subtext = btnData.subtext
        ? Text.color(
            dash_colors.grey,
            `(${btnData.subtext.replace(/^Last: /, "").replace(/m$/, "")})`,
          )
        : "";

      leftSide = Text.justify(half_width, mainText, subtext);
    } else {
      leftSide = " ".repeat(half_width);
    }

    const rightSide = renderTimerBar(timerData);

    return leftSide + rightSide;
  }

  function renderListLine(idx, listItem) {
    const num = idx + 6;
    const numStr = Text.color(dash_colors.grey, `${num}.`);
    if (!listItem) return `${numStr} `;

    return `${numStr} ${listItem.name || listItem}`;
  }

  function render() {
    const lines = [];

    // Line 1: Status | Emoji + Age
    const status = cell.data.status || "";
    const ageStr = calculateAge();
    lines.push(
      Text.justify(
        cell_width,
        "[hicon Whisper]  ".padEnd(ageStr.length),
        `${status} `,
        Text.color(dash_colors.grey, ageStr),
      ),
    );

    // Line 2: Blank
    lines.push("");

    // Lines 3-7 (idx 0-4): Button monitors + timers
    for (let i = 0; i < 5; i++) {
      const btnData = cell.data.buttons[i] || {};
      const timerData = cell.data.timers[i] || null;
      lines.push(renderButtonLine(i, btnData, timerData));
    }

    // Lines 8-9 (idx 5-6): List items
    const listItems = cell.data.listItems || [];
    lines.push(renderListLine(0, listItems[0]));
    lines.push(renderListLine(1, listItems[1]));

    cell.lines(lines);
  }

  function subscribeToButtonMonitors() {
    cell.data.monitorRefs = [];
    buttonMonitors.forEach((monitorName, idx) => {
      const monitor = Monitor.subscribe(monitorName, {
        connected: function () {
          this.refresh();
        },
        received: function (data) {
          const monitorData = data?.data;
          if (!monitorData) return;

          cell.data.buttons[idx] = monitorData;
          cell.flash();
          render();
        },
      });
      cell.data.monitorRefs[idx] = monitor;
    });
  }

  function subscribeToDurations() {
    Monitor.subscribe("whisper-durations", {
      connected: function () {
        this.refresh();
      },
      received: function (data) {
        const monitorData = data?.data;
        if (!monitorData) return;

        if (monitorData.status !== undefined) {
          cell.data.status = monitorData.status;
        }

        if (Array.isArray(monitorData.timers)) {
          cell.data.timers = monitorData.timers;
        }

        cell.flash();
        render();
      },
    });
  }

  function subscribeToList() {
    const fresh = snapshotGate();
    cell.listSocket = new CellWS(
      cell,
      Server.socket(
        {
          channel: "ListJsonChannel",
          channel_id: "list_360",
        },
        function (msg) {
          if (!msg.list_data) return;
          if (!fresh(msg.timestamp)) return;

          cell.data.listItems = msg.list_data.items || [];
          cell.flash();
          render();
        },
      ),
    );

    cell.listSocket.send({ get: true });
  }

  function setupIncantationSocket() {
    cell.speakSocket = new CellWS(
      cell,
      Server.socket("IncantationChannel", function () {}),
    );
  }

  function sendIncantationCommand(text) {
    if (cell.speakSocket) {
      cell.speakSocket.send({ action: "command", words: text });
    }
  }

  function removeListItem(listIdx) {
    const item = cell.data.listItems[listIdx];
    if (item && cell.listSocket) {
      cell.listSocket.send({ remove: item.name || item });
    }
  }

  cell = Cell.register({
    title: "Whisper",

    refreshInterval: Time.second(),
    flash: false,
    wrap: false,
    data: {
      status: "",
      buttons: [{}, {}, {}, {}, {}],
      timers: [],
      listItems: [],
    },
    oncontextmenu: function (evt, ctx) {
      if (ctx.lineIndex == null || ctx.charIndex == null) return;

      // List items render on lines 8-9, after the status, blank, and 5 button lines
      const listIdx = ctx.lineIndex - 7;
      if (listIdx < 0 || listIdx > 1) return;

      const numMatch = (ctx.lineEl?.textContent || "").match(/^\d+\.\s/);
      if (!numMatch || ctx.charIndex >= numMatch[0].length) return;

      evt.preventDefault();
      removeListItem(listIdx);
    },
    onload: function () {
      subscribeToButtonMonitors();
      subscribeToDurations();
      subscribeToList();
      setupIncantationSocket();
    },
    reloader: function () {
      render();
    },
    command: function (text) {
      text = text.trim();

      // Number command (1-5): execute button action
      if (/^[1-5]$/.test(text)) {
        const num = parseInt(text);
        const monitor = cell.data.monitorRefs[num - 1];
        if (monitor) {
          monitor.execute();
        }
        return;
      }

      // Remove list item: -6 or -7
      if (/^-[67]$/.test(text)) {
        const num = parseInt(text.match(/\d+/)[0]);
        removeListItem(num - 6);
        return;
      }

      // Log command: "Log ..."
      if (/^log\s+/i.test(text)) {
        const logText = text.replace(/^log\s+/i, "").trim();
        if (logText) {
          sendIncantationCommand(`Log Whisper ${logText}`);
        }
        return;
      }

      const itemText = text.replace(/^add\s+/i, "").trim();
      if (itemText && cell.listSocket) {
        cell.listSocket.send({ add: itemText });
      }
      return;
    },
  });
})();
