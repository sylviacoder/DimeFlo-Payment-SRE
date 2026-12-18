# Postmortem: slow responses + client retries caused duplicate transfers (SRE-555 chaos test)

**Date:** 2026-12-18 · **Severity:** SEV-1 equivalent (planned chaos test on the local stack, synthetic data only) · **Status:** final
**Blameless:** this document focuses on systems and processes, not individuals.
**Plan:** [2026-12-sre-555-chaos-plan.md](2026-12-sre-555-chaos-plan.md) · **Runbook:** [docs/runbook.md](../runbook.md)

## Summary

We delayed `POST /transfers` responses by 1.5 s after the transfer had already committed. The k6 payment client has a 1 s timeout, so every payment timed out, was retried with the same `clientReference`, and was applied again: **1,200 payments were duplicated (2,398 extra transfers)**. The duplicate and latency burn-rate alerts fired 2–3 minutes after the fault started. The ledger stayed balanced and no money was created. The availability SLO stayed green even though clients saw 67% of requests fail, because it only counts server-side 5xx.

## Impact

- **Payments affected:** 1,200 (synthetic k6 traffic; no real customers).
- **Extra transfers:** 2,398, moving **1,315,606 pence** (£13,156.06) that should not have moved.
- **Client-side failures:** 66.69% of k6 requests failed (timeouts). 1,197 payments gave up after 3 attempts, but their transfers had still been applied.
- **Duration:** chaos 19:58–20:08 (10 min). Alerts were active from 20:00–20:01: duplicate until 20:13, latency fast burn until 20:16, latency slow burn until 20:38.
- **Ledger:** 0 unbalanced transfers, total balance 20,000,000 pence (unchanged), checked at 20:01 and after the run.
- **Error budget consumed:**
  - **Latency SLO: −6546% remaining,** so the budget was spent about 66 times over. That figure reflects how new the SLO was, not only how bad the incident was. The SLO had only about 30 minutes of history, so this test made up most of its "30 days": about 67% of requests were slow against a 1% budget, roughly 66x the budget (1 − 66.46 = −65.46, shown as −6546%).
  - **With 30 days of real traffic, the same incident would use far less.** For example, at the test's 2 req/s for 30 days (about 5.2 million requests, a budget of about 51,800 slow requests), the roughly 3,600 slow requests during chaos would use about **7%** of the budget.
  - **Availability SLO:** none, since no 5xx were returned.

## Timeline (UTC)

The operator's clock was UTC+1; all times below are converted to UTC.

| Time | Event |
| --- | --- |
| 19:53 | k6 started at 2 payments/s. Steady-state checks passed. |
| 19:58 | Chaos on: `postCommitDelayMs` 1500. |
| 20:00–20:01 | Alert emails: **duplicate transfer**, **latency fast burn**, **latency slow burn**. Availability fast and slow burn stayed OK. |
| 20:01 | Ledger check: 0 unbalanced, total 20,000,000. |
| 20:08 | Chaos reset. |
| 20:13 | Duplicate monitor recovered. |
| 20:16 | Latency fast burn recovered, clearing on the short window: 1 h window 73.63x, 5 m window 0.5x. |
| 20:16:57–20:17:01 | About 6 unexpected client timeouts, 9 minutes after the reset. Cause unknown. |
| 20:18 | k6 finished: 3,001 payments; p(99) < 300 ms threshold failed. |
| 20:38 | Latency slow burn recovered, as the plan predicted. All monitors OK. |

## Results against the plan

T = k6 start (19:53). Chaos ran from T+5 to T+15, as planned.

| | Plan predicted | Actual | |
| --- | --- | --- | --- |
| Duplicate alert fires | T+6 to T+8 (19:59–20:01) | 20:00–20:01 | ✅ In range |
| Latency fast burn fires | T+7 to T+10 (20:00–20:03) | 20:00–20:01 | ✅ Early end of range |
| Latency slow burn fires | T+7 to T+10 | 20:00–20:01 | ✅ Early end of range |
| Availability alerts | Stay OK | Stayed OK | ✅ |
| Latency fast burn resolves | 5–8 min after reset (20:13–20:16) | 20:16 (8 min) | ✅ Late end of range |
| Duplicate alert resolves | 5–7 min after reset (20:13–20:15) | 20:13 (5 min) | ✅ Early end of range |
| Latency slow burn resolves | ~30 min after reset (~20:38) | 20:38 (30 min) | ✅ As predicted |
| Payments during chaos | ~1,200 | 1,200 duplicated | ✅ |
| Extra transfers | ~2,400 | 2,398 | ✅ |
| `transfer_gave_up` | ~1,200 | 1,197 | ✅ |
| Ledger balanced, total unchanged | Yes | Yes | ✅ |

**Detection was faster than the plan assumed.** The plan allowed "a few minutes" for Datadog to process metrics and evaluate monitors. In practice, every alert arrived **2–3 minutes after the fault started**. Every recovery landed inside its predicted window too.

## Root cause

1. **Why were payments applied more than once?** Each retry of a payment was stored as a new transfer.
2. **Why was a retry stored as new?** The API records `clientReference` but doesn't enforce it, so a repeated reference isn't recognised as the same payment.
3. **Why did the client retry?** The response arrived after the client's 1 s timeout, so the client couldn't tell that the payment had already succeeded.
4. **Why did the response arrive late?** The injected 1.5 s delay happened *after* COMMIT. This simulates a slow network or a failover dropping the reply: the money had already moved.
5. **Why is this a systemic problem?** Client and API have no idempotency contract. Retrying is the correct client behaviour after a timeout, but the API makes retries unsafe.

**Contributing factor (detection):** the availability SLI counts only server-side 5xx. Every request here returned `201` eventually, so availability stayed at 100% while clients saw 66.69% of requests fail. Only the latency SLO and the duplicate monitor caught the incident.

## What went well

- **The right alerts fired, quickly:** duplicate, latency fast burn and latency slow burn, all within 2–3 minutes. Availability stayed quiet, which was the expected control.
- **Ledger integrity held:** 0 unbalanced transfers, and the total stayed 20,000,000 throughout. Money moved twice, but none was created or lost.
- **The plan's maths held:** the predicted counts (1,200 payments, ~2,400 extra transfers, ~1,200 give-ups) matched the results within 3. Every alert fired inside its predicted window.
- **Fast burn recovered on the short window, as designed:** 5 m window at 0.5x while the 1 h window was still at 73.63x.

## What went badly

- **The availability SLO was blind to client failures.** It stayed green while two-thirds of client requests failed.
- **Recovery emails were misleading.** They repeated the alert text ("What's wrong: … is burning its error budget"), because the monitor messages had no `{{#is_alert}}` / `{{#is_recovery}}` sections. Fixed after the test (see action items).
- **The test used up the latency SLO's error budget** (−6546%). Planned chaos counts against the SLO like a real incident, so the budget no longer tells us how reliable the service really was.
- **k6's p99 (999 ms) understates real latency.** k6 stops timing at its 1 s client timeout, while the server held each response for at least 1.5 s.
- **Some of the run is unexplained** (next section).

## Open questions

These are **unexplained**. The data so far doesn't settle them, so they're recorded here rather than guessed at.

1. **About 6 client timeouts at 20:16:57–20:17:01,** 9 minutes after chaos was reset, with chaos already off.
2. **Retries vs extra transfers:** k6 counted 2,415 retries, but the database has 2,398 extra transfers, a gap of **17**.

Evidence to collect: k6 per-request output (`--out json`) for a rerun; `payments-api` logs and traces for 20:16:50–20:17:10 (Datadog APM and Logs, `service:payments-api env:local`); and the k6 retry count compared with `transfer completed` log lines per `clientReference`.

## Action items

| Action | Owner | Priority | Ticket | Due |
| --- | --- | --- | --- | --- |
| Enforce `clientReference` as an idempotency key: a repeated reference returns the original transfer instead of creating a new one. Then rerun this test and expect 0 duplicates. | Sylvia (payments-api owner) | P1 | Future work | Not set |
| Add a client-perceived or timeout-aware availability SLI, e.g. count requests slower than the client timeout (1 s) as failed, or measure from the client side. | Sylvia | P2 | Future work | Not set |
| ✅ **Done:** fixed alert wording. All 5 monitor messages in `terraform/modules/datadog-slos` now use `{{#is_alert}}` / `{{#is_recovery}}`, so recovery emails say **Resolved** (the duplicate one adds that existing duplicates still need reconciling). Takes effect on the next `terraform apply`. | Sylvia | P3 | SRE-555 | Done (2026-12-18) |
| Investigate the 20:17 timeout blip and the 17-retry gap ([open questions](#open-questions)). | Sylvia | P3 | Future work | Not set |
| Exclude planned chaos-test windows from the SLOs with an SLO correction (`datadog_slo_correction`, category `Scheduled Maintenance`), so the error budget reflects real incidents only. | Sylvia | P3 | Future work | Not set |
