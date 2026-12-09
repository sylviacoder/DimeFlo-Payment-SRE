// Custom metrics, sent to the Datadog agent over DogStatsD by dd-trace's built-in client.
// When the tracer isn't started (unit tests, migrations), dd-trace is a no-op and nothing is sent.
const tracer = require("dd-trace");

module.exports = {
  increment: (name, tags) => tracer.dogstatsd.increment(name, 1, tags),
};
