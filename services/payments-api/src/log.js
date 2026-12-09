// Structured JSON logs, one line per event, so Datadog can parse them without extra config.
// Inside a traced request, dd-trace adds dd.trace_id/dd.span_id so Datadog links the log to its trace.
const tracer = require("dd-trace");

function write(level, msg, fields = {}) {
  const line = { ts: new Date().toISOString(), level, service: "payments-api", msg, ...fields };
  const span = tracer.scope().active();
  if (span) tracer.inject(span.context(), "log", line);
  const out = level === "error" ? process.stderr : process.stdout;
  out.write(JSON.stringify(line) + "\n");
}

module.exports = {
  info: (msg, fields) => write("info", msg, fields),
  warn: (msg, fields) => write("warn", msg, fields),
  error: (msg, fields) => write("error", msg, fields),
};
