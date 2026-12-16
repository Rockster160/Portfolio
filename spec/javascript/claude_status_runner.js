// Prints the Claude status line for a handful of threads, as JSON for
// claude_status_spec.rb.
const { claudeStatusText } = await import(
  "../../app/javascript/src/pages/familiar/claude_status.js"
);

const full = {
  model:           "Opus 5.5",
  context_percent: 23,
  five_hour:       41,
  seven_day:       13,
};

console.log(JSON.stringify({
  laptop:       claudeStatusText({ mode: "claude", machine: "laptop", metadata: { claude_status: full } }),
  mini:         claudeStatusText({ mode: "claude", machine: "mini", metadata: { claude_status: full } }),
  no_plan:      claudeStatusText({
    mode:     "claude",
    machine:  "mini",
    metadata: { claude_status: { model: "Opus 5.5", context_percent: 4 } },
  }),
  never_run:    claudeStatusText({ mode: "claude", machine: "laptop", metadata: {} }),
  shell_thread: claudeStatusText({ mode: "bash", machine: "laptop", metadata: { claude_status: full } }),
}));
