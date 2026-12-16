// A Claude thread's status line: which Mac when it isn't the usual one, then the
// model, how much of the context is in use, and the plan's 5-hour and weekly
// usage, from what the Mac reported after the last turn.
export function claudeStatusText(convo) {
  if (!convo || convo.mode !== "claude") return "";

  const status = (convo.metadata && convo.metadata.claude_status) || {};
  return [
    convo.machine === "laptop" ? "laptop" : null,
    status.model || null,
    labeled(status.context_percent, (value) => `${value} ctx`),
    labeled(status.five_hour, (value) => `5h ${value}`),
    labeled(status.seven_day, (value) => `wk ${value}`),
  ]
    .filter(Boolean)
    .join(" · ");
}

// A figure the Mac never sent is left out, rather than shown as 0%.
function labeled(value, label) {
  if (typeof value !== "number" || !Number.isFinite(value)) return null;

  return label(`${Math.round(value)}%`);
}
