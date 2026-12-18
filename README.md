# DimeFlo

DimeFlo is a small payments service (Node.js API, Postgres double-entry ledger, web console), run the way an SRE team would run a production system. The problem it tackles is a classic payments failure: a response arrives late, the client retries, and the customer is **charged twice**, with no alert. The project defines what "reliable" means for payments, measures it in Datadog, alerts before customers notice, documents the response, and then proves the setup with a chaos test.

## What this project shows

- **SLOs for payments:** availability, latency and a zero-duplicates correctness objective → [docs/slo.md](docs/slo.md)
- **Datadog as Terraform:** APM tracing and custom metrics in the API ([metrics.js](services/payments-api/src/metrics.js)), an agent in Docker Compose, and the dashboard, SLOs and monitors as reusable Terraform modules → [datadog-dashboard](terraform/modules/datadog-dashboard), [datadog-slos](terraform/modules/datadog-slos)
- **Burn-rate alerting:** multi-window fast and slow burn alerts (14.4x and 6x) for each SLO, plus a duplicate-transfer alert → [datadog-slos/main.tf](terraform/modules/datadog-slos/main.tf)
- **Runbook:** one section per alert, written to be followed at 3am, including how to reconcile duplicated payments → [docs/runbook.md](docs/runbook.md)
- **Chaos test and postmortem:** a planned experiment with predicted alert timings, then a blameless postmortem comparing the results with the prediction → [plan](docs/postmortems/2026-12-sre-555-chaos-plan.md), [postmortem](docs/postmortems/2026-12-18-latency-retries-duplicates.md)

## Headline result

> **Chaos test (SRE-555):** delaying responses by 1.5 s made a retrying payment client time out and resend every payment. **1,200 payments were duplicated**, and the duplicate and latency burn-rate alerts fired **2–3 minutes** after the fault started. The double-entry ledger stayed balanced throughout.
> The test also found a blind spot: the server-side availability SLI stayed at 100% while clients saw **67% of requests fail**.
> → [Read the postmortem](docs/postmortems/2026-12-18-latency-retries-duplicates.md)

## Architecture

```mermaid
flowchart LR
  browser["Browser"] --> web["Web console<br/>nginx, :3000"]
  web -- "/api proxy" --> api["payments-api<br/>Node.js, Express, dd-trace"]
  k6["k6 load test<br/>retries on timeout"] --> api
  api --> db[("Postgres<br/>transfers + double-entry ledger")]
  api -- "traces, DogStatsD metrics" --> agent["Datadog agent"]
  web -. "container logs" .-> agent
  api -. "container logs" .-> agent

  subgraph dd["Datadog"]
    dash["Dashboard"]
    slos["SLOs<br/>availability, latency"]
    mon["Monitors<br/>burn-rate, duplicates"]
  end

  agent --> dd
  tf["Terraform<br/>envs/local"] -- "Datadog API" --> dd
  mon -- "alert email links to" --> rb["Runbook<br/>docs/runbook.md"]
  ci["GitHub Actions CI"] -. "npm test, docker build" .-> api
  ci -. "fmt check, validate" .-> tf
```

Everything above runs locally with Docker Compose, apart from Datadog itself. The repo also has Terraform for an AWS deployment; see [AWS infrastructure](#aws-infrastructure).

## Screenshots

**Dashboard** during the chaos test:

![Datadog dashboard during the chaos test](docs/images/dashboard.png)

**Monitors** during the test: duplicate, latency fast burn and latency slow burn firing; both availability monitors still OK:

![Datadog Monitors list: three alerts firing, two availability monitors OK](docs/images/alerts-firing.png)

**SLO error budget** after the test:

![Latency SLO error budget after the chaos test](docs/images/slo-budget.png)

## Service level objectives

All are measured over 30 days on `POST /transfers`. Details: [docs/slo.md](docs/slo.md).

| SLO | Target | Measured from |
| --- | --- | --- |
| Availability (no 5xx) | 99.9% | APM trace metrics (hits, errors) |
| Latency under 300 ms | 99% | APM latency distribution (threshold query) |
| Correctness: payments applied exactly once | 0 duplicates, no error budget | `dimeflo.transfers.duplicate` custom metric |

## Run it locally

You need Docker Desktop, plus a Datadog account for the monitoring part.

```bash
cp .env.example .env        # set DD_API_KEY, DD_APP_KEY, DD_SITE, TF_VAR_alert_notify
docker compose up --build
# web console: http://localhost:3000   API: curl localhost:8081/readyz
```

`.env` is git-ignored. Never commit a real key.

**Create the Datadog dashboard, SLOs and monitors** (Git Bash):

```bash
cd terraform/envs/local
set -a; source <(tr -d '\r' < ../../../.env); set +a
export TF_VAR_datadog_site="$DD_SITE"
terraform init
terraform plan -out=datadog.tfplan
terraform apply datadog.tfplan
```

The latency SLO needs percentiles enabled for `trace.express.request` in Datadog's Metrics Summary.

**What Datadog receives:**
- **APM traces** for `payments-api`: Express requests and Postgres queries.
- **Logs** from all containers. API logs carry trace IDs, so a log links to its trace.
- **Metrics:** `dimeflo.transfers.created` and `dimeflo.transfers.duplicate`.

**Reproduce the chaos test:** follow the [chaos test plan](docs/postmortems/2026-12-sre-555-chaos-plan.md).

## AWS infrastructure

Terraform in [terraform/envs/dev](terraform/envs/dev) defines:
- a VPC;
- EKS with a managed node group;
- RDS Postgres, with the master password in Secrets Manager and optional Multi-AZ.

[k8s/payments-api](k8s/payments-api) has Kubernetes manifests for the API. CI checks the formatting of this Terraform and validates it. The SLO, alerting and chaos work above runs on the local stack, not on AWS.

```bash
cd terraform/envs/dev
cp terraform.tfvars.example terraform.tfvars   # set your IP
terraform init && terraform plan
```

Applying this creates **billable** AWS resources (EKS, NAT gateway, RDS). Run `terraform destroy` when you finish.

## CI

GitHub Actions:
- **[payments-api](.github/workflows/payments-api.yml):** runs the unit tests and builds the Docker image.
- **[terraform](.github/workflows/terraform.yml):** checks `fmt` across all Terraform and validates `envs/dev`.

## Repository layout

```text
services/       payments-api (Node.js), web console (nginx), reconciler (placeholder)
terraform/      modules: network, eks, rds, datadog-dashboard, datadog-slos
                envs: dev (AWS), local (Datadog)
k8s/            Kubernetes manifests for payments-api
chaos/          k6 load test with client retries, correctness SQL checks
docs/           SLOs, runbook, postmortems and chaos plans (docs/postmortems/)
.github/        CI workflows, issue templates
```

## Roadmap

Epic: SRE-550.

- [x] SRE-551 Define SLOs ([docs/slo.md](docs/slo.md))
- [x] SRE-552 Datadog: agent, APM tracing, transfer metrics, dashboard as code
- [x] SRE-553 SLOs and burn-rate alerts in Datadog, as code
- [x] SRE-554 Alert runbook ([docs/runbook.md](docs/runbook.md))
- [x] SRE-555 Chaos test (slow responses + client retries) and postmortem ([postmortem](docs/postmortems/2026-12-18-latency-retries-duplicates.md))

Future work (no ticket yet):

- Idempotency: reject reused client references, then rerun the chaos test and expect 0 duplicates
- A timeout-aware availability SLI, so slow-but-successful responses count as client failures
- SLO corrections, so planned chaos tests don't use up the error budget
- Error budget policy ([placeholder](docs/error-budget-policy.md))
- Reconciler job and a reconciliation SLO
