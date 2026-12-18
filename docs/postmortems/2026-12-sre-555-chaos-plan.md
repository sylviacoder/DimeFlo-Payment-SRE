# SRE-555 chaos test plan: slow responses + client retries

**Status:** run on 2026-12-18. Results: [2026-12-18-latency-retries-duplicates.md](2026-12-18-latency-retries-duplicates.md)
**Environment:** local `docker compose` stack only (service `payments-api`, env `local`).
**Runbook:** [docs/runbook.md](../runbook.md)

## Hypothesis

If `POST /transfers` responses are delayed past the client's 1 s timeout, a retrying client sends the same payment again, and because `clientReference` isn't enforced, every retry is applied as a new transfer. We expect, within about 15 minutes of starting traffic:

1. the **duplicate transfer** alert to fire;
2. the **latency fast-burn** alert to fire;
3. the **availability** alerts to stay quiet, because a slow response is still a `201`;
4. the ledger to stay balanced and no money to be created. Money moves twice; it isn't invented.

## How the failure is produced

- **Client:** [chaos/load/transfers-with-retries.js](../../chaos/load/transfers-with-retries.js). It has a 1 s timeout and up to 2 retries, and resends the **same `clientReference`**, like a real payment client. No changes were needed.
- **Fault:** the chaos `postCommitDelayMs` setting. The transfer commits, the duplicate metric is sent, and then the response is held back.
- **Result:** with a 1,500 ms delay, every attempt times out, so each payment is sent 3 times. That's 3 transfers per payment, or **2 duplicates per payment**.

## Settings and the maths

| Setting | Value | Why |
| --- | --- | --- |
| `postCommitDelayMs` | **1500** | Above the 1 s client timeout, so every attempt is retried. Above 300 ms, so every request counts as slow. |
| k6 `RATE` | **2 payments/s** | Keeps the data small (about 2,400 duplicates) and still gives 120–360 requests a minute. The burn rate is a ratio, so the rate doesn't change when the alerts fire. |
| Baseline before chaos | **5 min** | Gives a clean steady state to compare against. |
| Chaos duration | **10 min** | Leaves margin for Datadog's delay in processing metrics and evaluating monitors. |
| Recovery traffic | **10 min** | The alerts resolve on good data instead of going quiet with no data. |

**Latency fast burn** (SLO 99%, so the error budget is 1%; alert when the burn rate is above 14.4 over both 1 h and 5 m):

- The burn rate is the bad fraction divided by 0.01, so it alerts once slow requests are above **14.4%** of requests in *both* windows.
- During chaos, every request is slow, and the API receives **3 × 2 = 6 req/s** (each payment is tried 3 times). Before chaos it receives 2 req/s, all fast.
- **5 m window, 1 minute into chaos:** 4 min × 120 fast = 480 vs 1 min × 360 slow = 360. 360 / (480 + 360) = **43%** > 14.4% ✓
- **1 h window, starting from a fresh stack** (5 min baseline): bad fraction = 6c / (2 × 5 + 6c) = 3c / (5 + 3c), where c is minutes of chaos. The rate cancels out. That's above 14.4% once c > 0.28 min (**about 17 seconds**) ✓
- **Worst case:** if the API already had a full hour of normal traffic, it needs c > 0.056 × 60 = **3.4 min** of chaos. 10 min covers it.
- So the condition is true after about 1 minute of chaos. Datadog's delay processing trace metrics and evaluating monitors (a few minutes, estimated) sets when the alert actually arrives.

**Duplicates:** the first retry creates the first duplicate, about 1 s after chaos starts. The monitor alerts on any duplicate in the last 5 minutes, so the delay is only the 10 s DogStatsD flush plus one monitor evaluation.

**Slow burn** (above 6x over 6 h and 30 m) will also fire. Its condition (more than 6% slow) is met even sooner. That's expected.

**Recovery:** after chaos is removed, the 5 m window drops below 14.4% bad after about **4.7 min** of clean traffic:
3(5 − x) / (3(5 − x) + x) < 0.144 → x > 4.73.
The duplicate monitor clears after 5 minutes with no duplicates. Slow burn clears once the chaos period leaves its 30-minute window, about **30 min** after the reset.

## Prerequisites

- [ ] `.env` has `DD_API_KEY`, `DD_APP_KEY`, `DD_SITE`, `TF_VAR_alert_notify`.
- [ ] Percentiles are enabled for `trace.express.request` in Datadog's Metrics Summary. The latency SLO's threshold queries need them.
- [ ] `terraform apply` has been run in `terraform/envs/local`, so the dashboard, SLOs and monitors exist.
- [ ] Docker Desktop is running. (k6 isn't installed locally, so it runs from the `grafana/k6` image.)
- [ ] You're fine with the local database being wiped. `docker compose down` resets it, and there's no volume.

## Steady-state checks (all must pass before chaos)

Run in Git Bash from the repo root.

```bash
curl -s localhost:8081/readyz          # {"status":"ready"}
curl -s localhost:9090/admin/chaos     # postCommitDelayMs 0, errorRate 0
docker compose exec -T postgres psql -U dimeflo -d dimeflo < chaos/queries/duplicate-transfers.sql
#   check 1: 0 | 0 | 0   check 2: 0   check 3: 20000000
```

In Datadog:
- **Dashboard payments-api (local):** request rate about 2/s, error rate 0, **p99 latency POST /transfers** below the 300 ms line, the duplicate tile at **0**.
- **Monitors** (search `service:payments-api env:local`): all 5 are **OK**.
- **APM → payments-api:** traces are arriving.

## Commands, in order

Use **two terminals**: A for traffic, B for chaos and checks. T = when k6 starts.

**1. Start a clean stack** (terminal B, about T−5 min)

```bash
docker compose down                  # wipes local data: clean balances, no old duplicates
docker compose up --build -d
docker compose ps                    # all services running, migrate exited 0
```

**2. Start traffic** (terminal A, T+0). This runs for 25 minutes: 5 baseline, 10 chaos, 10 recovery.

```bash
docker run --rm -i --name k6-chaos \
  -e BASE_URL=http://host.docker.internal:8081 -e RATE=2 -e DURATION=25m \
  grafana/k6 run - < chaos/load/transfers-with-retries.js
```

**3. Steady state** (T+0 to T+5): run the checks above. If any fail, stop here.

**4. Inject chaos** (terminal B, T+5). Note the exact time.

```bash
curl -s -X POST localhost:9090/admin/chaos -H 'content-type: application/json' -d '{"postCommitDelayMs":1500}'
```

**5. Watch** (T+5 to T+15)

- **Datadog Monitors** (`service:payments-api env:local`): note the time each alert fires.
- **Dashboard:** p99 latency jumps to about 1.5 s; the duplicate tile turns red; the request rate goes to about 6/s.
- **Web console** (`localhost:3000`): DUPLICATE rows appear in Recent transfers.
- **Database**, every 2–3 minutes (terminal B):
  ```bash
  docker compose exec -T postgres psql -U dimeflo -d dimeflo < chaos/queries/duplicate-transfers.sql
  ```
  Check 1 grows. **Check 2 must stay 0, and check 3 must stay 20000000.**

**6. Remove chaos** (terminal B, T+15, or earlier on [abort](#abort-conditions)). Note the time.

```bash
curl -s -X POST localhost:9090/admin/chaos/reset
```

**7. Recovery** (T+15 to T+25): leave k6 running. Watch the duplicate and fast-burn alerts resolve. k6 stops by itself at T+25.

**8. Stop k6** (only if you need to stop it early):

```bash
docker stop k6-chaos
```

**9. Capture evidence** for the postmortem (start from [TEMPLATE.md](TEMPLATE.md)), before you clean up:

- the final output of `chaos/queries/duplicate-transfers.sql`;
- the k6 summary (`transfer_retries`, `transfer_gave_up`, the failed `p(99)<300` threshold);
- alert fire and resolve times, and screenshots of the dashboard and monitors.

**10. Clean up:** optionally practise the [duplicate reconciliation](../runbook.md#3-reconcile) from the runbook, then `docker compose down`.

## Abort conditions

Run `curl -s -X POST localhost:9090/admin/chaos/reset` and `docker stop k6-chaos` straight away if:

- **The ledger or money total is wrong.** Check 2 isn't 0, or check 3 isn't 20000000. That would be a real correctness bug, not the expected duplication.
- **Any 5xx or availability alert appears.** This test shouldn't produce errors, so something else is broken.
- **`insufficient funds` (422) shows up in k6 checks.** Accounts are draining, and the test is no longer measuring what we think.
- **The API or Postgres stops being ready** (`/readyz` isn't 200), or containers restart.
- **Either expected alert hasn't fired 15 minutes after injecting chaos.** Stop and look into the monitoring pipeline; don't let the test run on.
- **Chaos is pointed at anything other than this local stack.** The admin port only listens on `127.0.0.1`. Never run this anywhere else.

## Expected alerts and timings

The timings are estimates: Datadog's metric and monitor delay is assumed to be a few minutes.

| Monitor | Expected | Fires (approx.) | Resolves (approx.) |
| --- | --- | --- | --- |
| `[LOCAL] payments-api: duplicate transfer created` | Fires | T+6 to T+8 | about 5–7 min after reset (T+20 to T+22) |
| `[LOCAL] POST /transfers latency under 300 ms (local): fast error budget burn` | Fires | T+7 to T+10 | about 5–8 min after reset (T+20 to T+23) |
| `[LOCAL] POST /transfers latency under 300 ms (local): slow error budget burn` | Fires | T+7 to T+10 | about 30 min after reset (around T+45) |
| `[LOCAL] POST /transfers availability (local)`, fast and slow | **Stays OK** | | |

**Other expected side effects (not failures):**
- **Latency SLO error budget:** most of it is used up, because the SLO has very little history.
- **k6:** fails its `p(99)<300` threshold and exits non-zero. `transfer_gave_up` is about 1,200: every payment during chaos times out 3 times. The transfers were still applied, each one 3 times.
- **Data volume:** 10 min × 60 s × 2/s = about 1,200 payments during chaos. Each is applied 3 times, so about **2,400 duplicate transfers** (3,600 transfers in total). Over the whole 25-minute run, k6 sends about 3,000 payments.
