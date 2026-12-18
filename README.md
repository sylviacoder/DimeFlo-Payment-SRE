# DimeFlo

**A payments platform on AWS EKS, built and operated to SRE standards.**


## The problem

An incident starts the project: during a database failover, client retries caused 37 customers to be charged twice, and no alert fired. The work below answers three questions:

1. What does "reliable" mean for a payments system, in numbers?
2. Can we measure it and get paged before customers notice?
3. Can we prove the double charge can't happen again?

## Architecture

```text
Client --> ALB (TLS) --> EKS: payments-api --> RDS Postgres (Multi-AZ)
                              reconciler   --> ledger vs processor check
                              Datadog agent --> APM, logs, SLOs, monitors
```

| Layer | Tooling |
| --- | --- |
| Infrastructure | Terraform modules (network, eks, rds), S3 remote state |
| Compute | Amazon EKS, managed node group |
| Data | RDS Postgres, password managed in Secrets Manager |
| Observability | Datadog APM, logs, SLOs and monitors as code |
| Reliability testing | Chaos experiments, k6 load tests |
| CI | GitHub Actions: fmt, validate, plan |

## Service level objectives

| SLI | Target (28 days) |
| --- | --- |
| Transfer availability (non-5xx on `POST /transfers`) | 99.9% |
| Transfer latency under 300 ms | 99% |
| Duplicate transfers per idempotency key | 0 |
| Ledger reconciled with processor within 5 minutes | 99.95% |

Details: [docs/slo.md](docs/slo.md) and [docs/error-budget-policy.md](docs/error-budget-policy.md). When an alert fires: [docs/runbook.md](docs/runbook.md).

## Roadmap

Epic: SRE-550.

- [x] SRE-551 Define SLOs ([docs/slo.md](docs/slo.md))
- [x] SRE-552 Datadog: agent, APM tracing, transfer metrics, dashboard as code
- [x] SRE-553 SLOs and burn-rate alerts in Datadog, as code
- [x] SRE-554 Alert runbook ([docs/runbook.md](docs/runbook.md))
- [ ] SRE-555 Chaos test (reproduce duplicate transfers during database failover) and postmortem

Future work (no ticket yet):

- Idempotency: reject reused client references, then rerun the chaos test
- Error budget policy

## Repository layout

```text
terraform/      modules/ (network, eks, rds, datadog-dashboard, datadog-slos), envs/dev (AWS), envs/local (Datadog)
services/       payments-api, web console, reconciler
k8s/            Kubernetes manifests
chaos/          chaos experiments and k6 load tests
docs/           SLOs, alert runbook (docs/runbook.md), error budget policy,
                postmortems and chaos test plans (docs/postmortems/)
```

## Run it

```bash
cd terraform/envs/dev
cp terraform.tfvars.example terraform.tfvars   # set your IP
terraform init
terraform plan
terraform apply
```

This creates billable AWS resources (EKS, NAT gateway, RDS). Run `terraform destroy` when you finish.

## Monitoring (Datadog)

The local stack ships traces, logs and metrics to Datadog through an agent container.

```bash
cp .env.example .env      # then set DD_API_KEY (and DD_SITE if you're not on datadoghq.com)
docker compose up --build
```

- **APM:** `payments-api` is traced automatically (Express requests and Postgres queries) as service `payments-api`, env `local`.
- **Logs:** all containers' logs are collected. `payments-api` logs carry trace IDs, so you can jump from a trace to its logs.
- **Metrics:** `dimeflo.transfers.created` counts every transfer. `dimeflo.transfers.duplicate` counts transfers whose reference was already used: the double-payment bug reproduced in SRE-555.
- **Alerts:** SLO burn-rate and duplicate-transfer monitors. Each alert links to its section of the **[runbook](docs/runbook.md)**.
- **As code:** the dashboard is in `terraform/modules/datadog-dashboard` (SRE-552); the SLOs and monitors are in `terraform/modules/datadog-slos` (SRE-553). Both are applied from `terraform/envs/local`.

`.env` is git-ignored. Never commit a real API key.


