# DimeFlo alert runbook

For the Datadog alerts in `terraform/modules/datadog-slos`, service **payments-api**, env **local** (the `docker compose` stack). SLO definitions: [slo.md](slo.md).

| Alert | Priority | Act |
| --- | --- | --- |
| [Duplicate transfer created](#duplicate-transfers) | P1 | **Now.** Money has moved twice. |
| [SLO burn rate](#fast-burn-vs-slow-burn), fast | P1 | **Now.** |
| [SLO burn rate](#fast-burn-vs-slow-burn), slow | P2 | Same working day. |

## Before you start

Run commands from the repo root (Git Bash).

| What | Where |
| --- | --- |
| API | `localhost:8081` |
| Admin / chaos controls | `localhost:9090` (bound to localhost only) |
| Web console | `localhost:3000` |
| Database shell | `docker compose exec -T postgres psql -U dimeflo -d dimeflo` |
| Datadog dashboard | Dashboards → **payments-api (local)** |
| Datadog SLOs | Service Management → SLOs → search `POST /transfers` |

**Check chaos first, for every alert.** Fault injection is switched on in the local stack (`CHAOS_ENABLED=true`):

```bash
curl -s localhost:9090/admin/chaos
# healthy: {"enabled":true,"postCommitDelayMs":0,"errorRate":0}
curl -s -X POST localhost:9090/admin/chaos/reset   # if either value isn't 0
```

## Fast burn vs slow burn

Burn rate is how fast the error budget is being spent. **1x** would use exactly the whole 30-day budget in 30 days.

- **Fast burn: above 14.4x for 1 hour, still true over the last 5 minutes.** That's 2% of the month's budget in an hour; at that pace it's all gone in about 2 days. Something is broken now. **P1: start immediately.**
- **Slow burn: above 6x for 6 hours, still true over the last 30 minutes.** That's 5% of the budget in 6 hours; all gone in about 5 days. A steady leak. **P2: fix it the same working day, not at 3am.**
- If both fire, treat it as fast burn.
- After the fix, a fast-burn alert clears within about 5–8 minutes and a slow-burn alert within about 30 minutes, once the **short** window drops below the threshold. The long window can still look terrible at that point (73.63x in SRE-555 while the 5 m window was 0.5x); that's normal, not a relapse.
- **Timing (measured in SRE-555):** alerts arrived 2–3 minutes after the fault started. When an alert fires, assume the problem began a few minutes earlier.
- **Recovery emails say "Resolved".** (Before the SRE-555 wording fix was applied, they repeated the alert text. If you get an old-style email, check the subject for alert or recovery.) A duplicate-transfer recovery only means no *new* duplicates: the existing ones still need [reconciling](#3-reconcile).

## Availability SLO burn rate

**What it means:** `POST /transfers` is returning 5xx errors faster than the SLO allows. The SLO: 99.9% of `POST /transfers` requests succeed (no 5xx) over 30 days, so the budget is about 1 failed payment in 1,000. 4xx responses (bad input, insufficient funds) don't count.

**User impact:** payments fail and the console shows "Not sent". Retrying clients, like the k6 load test, resend and add load.

### Confirm (2 minutes)

1. Open the **SLO status** link in the alert, and check the remaining error budget on **POST /transfers availability (local)**.
2. APM → Services → **payments-api**, env `local` → resource **POST /transfers** → Errors. Open a failing trace:
   `service:payments-api env:local resource_name:"POST /transfers" status:error`
3. Logs: `service:payments-api env:local status:error`. Read the `msg` and `code` fields.
4. Locally:
   ```bash
   docker compose ps
   curl -s localhost:8081/readyz    # {"status":"ready"} = API up and database reachable
   ```

### Likely causes

| What you see | Cause |
| --- | --- |
| `503` `service unavailable (chaos)` | Chaos `errorRate` is above 0 |
| `500`; `/readyz` says `database unreachable`; `postgres` not running | Postgres is down |
| `500`, log `code` `57014` | A query hit the 5 s statement timeout: the database is overloaded or locked |
| `500`, log `timeout exceeded when trying to connect` | The connection pool (10 connections) is exhausted |
| No traces at all, `payments-api` not running | The API is down. Restart it (step 3 below) |

### Fix

1. Reset chaos: `curl -s -X POST localhost:9090/admin/chaos/reset`
2. Postgres down?
   ```bash
   docker compose up -d postgres
   docker compose logs --since 15m postgres
   ```
3. API errors:
   ```bash
   docker compose logs --since 15m payments-api | grep '"level":"error"'
   docker compose restart payments-api   # graceful: in-flight transfers finish first
   ```
4. Load test running? Stop it with `Ctrl+C`.
5. Check that payments work again (this moves £1 between two seeded accounts):
   ```bash
   curl -s -w "\n%{http_code}\n" -X POST localhost:8081/transfers -H 'content-type: application/json' \
     -d "{\"fromAccount\":\"DF-00000001\",\"toAccount\":\"DF-00000002\",\"amountPence\":100,\"clientReference\":\"runbook-check-$(date +%s)\"}"
   # expect 201
   ```
   Then watch the error graph flatten and the alert clear.

### Escalate

- **When:** fast burn still firing 30 minutes after the fix, or the error budget is under 25%.
- **Who:** the payments-api owner. *Gap:* there's no on-call rotation or error budget policy yet (future work), so these thresholds are a judgement call for now.

## Latency SLO burn rate

**What it means:** too many `POST /transfers` requests are taking 300 ms or longer. The SLO: 99% under 300 ms over 30 days, so the budget is about 1 slow payment in 100.

**User impact:** "Send" feels slow. Slow responses make people click again and make clients time out and retry. With no idempotency yet, each retry is a **duplicate transfer**, so check the duplicate monitor too.

**Don't trust a green availability SLO here.** It only counts server 5xx. A response slower than the client's timeout (1 s for k6) is a failure for the client but a success for the SLO. In SRE-555, clients saw 67% failures while availability stayed at 100%. If p99 latency is above 1 s, treat payments as failing.

### Confirm (2 minutes)

1. Open the **SLO status** link in the alert: **POST /transfers latency under 300 ms (local)**.
2. Dashboard **payments-api (local)** → **p99 latency POST /transfers**, against the 300 ms line.
3. Open slow traces in APM:
   `service:payments-api env:local resource_name:"POST /transfers" @duration:>300ms`
   In a slow trace, see where the time went:
   - **Long `pg` spans:** the database is slow or locked.
   - **Fast `pg` spans, then a long gap after `COMMIT`:** the chaos post-commit delay.
   - **A long wait before the first `pg` span:** waiting for a database connection.

### Likely causes

| What you see | Cause |
| --- | --- |
| Gap after `COMMIT` in traces | Chaos `postCommitDelayMs` is above 0 |
| Request-rate spike on the dashboard | A load test or traffic spike |
| Many sessions waiting on `Lock` (query below) | Many transfers locking the same accounts at once (each transfer locks its two account rows until it commits) |
| Log `timeout exceeded when trying to connect` | The connection pool (10 connections) is exhausted |

To check what database sessions are waiting on, run in the database shell:

```sql
SELECT wait_event_type, state, count(*)
FROM pg_stat_activity WHERE datname = 'dimeflo'
GROUP BY 1, 2 ORDER BY 3 DESC;
```

### Fix

1. Reset chaos: `curl -s -X POST localhost:9090/admin/chaos/reset`
2. Stop any load test (`Ctrl+C`).
3. If sessions are still waiting on `Lock` with no load running, restart the API: `docker compose restart payments-api`. Unfinished transactions roll back, and every transfer is all-or-nothing, so this is safe.
4. Check that one payment is fast again:
   ```bash
   curl -s -o /dev/null -w "%{http_code} %{time_total}s\n" -X POST localhost:8081/transfers -H 'content-type: application/json' \
     -d "{\"fromAccount\":\"DF-00000001\",\"toAccount\":\"DF-00000002\",\"amountPence\":100,\"clientReference\":\"runbook-check-$(date +%s)\"}"
   # expect: 201 and under 0.3s
   ```
5. Check the [duplicate transfers](#duplicate-transfers) monitor. Slowness is how duplicates start.

### Escalate

Use the same rules as [availability](#escalate). Escalate straight away if duplicates appeared during the slowdown.

## Duplicate transfers

**What it means:** one payment (one `clientReference`) was applied more than once, so a customer has been charged twice. The correctness SLO allows **zero** duplicates and has no error budget. **Always P1.**

**Why it happens:** the API stores `clientReference` but doesn't enforce it (the bug reproduced in SRE-555; the fix is future work). Anything that sends the same payment again creates a new transfer:

- The console's **Send with retry** button, which sends every payment twice on purpose.
- A client retrying after a timeout once the money had already moved, for example the k6 test `chaos/load/transfers-with-retries.js` (1 s timeout, 2 retries) combined with chaos `postCommitDelayMs` or a latency incident.

A chaos `503` (`errorRate`) is returned before anything is written, so retrying those doesn't create duplicates.

### 1. Stop the damage (5 minutes)

1. Reset chaos: `curl -s -X POST localhost:9090/admin/chaos/reset`
2. Stop retrying clients: `Ctrl+C` any k6 run, and stop using **Send with retry**.
3. Still getting new duplicates (the monitor value rises, or the list in step 2 keeps growing)? Stop payments completely:
   ```bash
   docker compose stop web payments-api
   ```
   An outage is better than charging people twice. *Gap:* until the idempotency fix (future work), there's no way to reject only reused references.

### 2. Find the affected transfers

Logs for one payment: `service:payments-api env:local "transfer completed" @client_reference:<reference>`

To list every duplicate, run in the database shell. `copy = 1` is the real payment, and `copy` 2 and up are the duplicates:

```sql
WITH copies AS (
  SELECT t.*, row_number() OVER (PARTITION BY client_reference ORDER BY created_at, id) AS copy,
         count(*)     OVER (PARTITION BY client_reference) AS copies
  FROM transfers t WHERE client_reference IS NOT NULL
)
SELECT c.client_reference, c.copy, c.id, c.created_at,
       fa.account_number AS from_account, ta.account_number AS to_account, c.amount_pence
FROM copies c
JOIN accounts fa ON fa.id = c.from_account_id
JOIN accounts ta ON ta.id = c.to_account_id
WHERE c.copies > 1
ORDER BY c.client_reference, c.copy;
```

For totals (how many payments, how many extra transfers, how much money moved):

```bash
docker compose exec -T postgres psql -U dimeflo -d dimeflo < chaos/queries/duplicate-transfers.sql
```

### 3. Reconcile

Reverse each duplicate with a new, opposite transfer through the API. **Never edit balances or delete rows in SQL:** the ledger has to stay double-entry, and the original rows are the audit trail.
*Gap:* there's no refund endpoint or reconciliation job yet (`services/reconciler` is only a README).

1. Generate one reversal command per duplicate. Duplicates that already have a reversal are skipped, so this step is safe to re-run:
   ```bash
   docker compose exec -T postgres psql -U dimeflo -d dimeflo -At > reversals.sh <<'SQL'
   WITH copies AS (
     SELECT t.*, row_number() OVER (PARTITION BY client_reference ORDER BY created_at, id) AS copy
     FROM transfers t WHERE client_reference IS NOT NULL
   )
   SELECT format(
     $$curl -s -X POST localhost:8081/transfers -H 'content-type: application/json' -d '{"fromAccount":"%s","toAccount":"%s","amountPence":%s,"clientReference":"reversal-%s"}'; echo$$,
     ta.account_number, fa.account_number, c.amount_pence, c.id)
   FROM copies c
   JOIN accounts fa ON fa.id = c.from_account_id
   JOIN accounts ta ON ta.id = c.to_account_id
   WHERE c.copy > 1
     AND NOT EXISTS (SELECT 1 FROM transfers r WHERE r.client_reference = 'reversal-' || c.id)
   ORDER BY c.created_at;
   SQL
   ```
2. **Read `reversals.sh`.** Each line sends the money back from the account that received it to the account that paid, for the same amount.
3. Run it **once**: `bash reversals.sh`. Every line should print `"status":"completed"`.
   - **`insufficient funds`:** the recipient has already spent the money. Leave that one and escalate it.
   - **A line failed or timed out:** don't run the file again. Repeat step 1 (it skips reversals that went through), then run the new file.
4. Verify:
   - Repeat step 1. `reversals.sh` should now be empty.
   - Run `chaos/queries/duplicate-transfers.sql`: `unbalanced_transfers` must be `0`, and `total_balance_pence` must be unchanged (`20000000` for seeded data). Check 1 still counts the duplicates, which is expected: the originals stay as the audit trail, with a reversal next to each.
5. Delete `reversals.sh`.

The monitor clears once 5 minutes pass with no new duplicates.

### 4. Escalate: always

- **Now:** the payments-api owner. In a real environment, also whoever handles customer refunds and communication. *Gap:* these contacts aren't defined yet.
- Write it up with [docs/postmortems/TEMPLATE.md](postmortems/TEMPLATE.md). The permanent fix (an idempotency key) is future work.

## Known gaps

- No on-call rotation or escalation contacts.
- No error budget policy yet (future work).
- No server-side block on reused `clientReference` (future work).
- The availability SLI is server-side only, so client timeouts don't count against it (future work: a timeout-aware SLI; see the [SRE-555 postmortem](postmortems/2026-12-18-latency-retries-duplicates.md)).
- No refund or reversal endpoint, and no reconciler job.
- This runbook only covers the local compose stack. Kubernetes isn't sending data to Datadog yet.
