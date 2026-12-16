module "payments_api_dashboard" {
  source = "../../modules/datadog-dashboard"

  service = "payments-api"
  env     = "local"

  # docs/slo.md: 99% of transfer requests complete in under 300 ms.
  latency_resource = "POST /transfers"
}

module "payments_api_slos" {
  source = "../../modules/datadog-slos"

  service      = "payments-api"
  env          = "local"
  notify       = var.alert_notify
  datadog_site = var.datadog_site
  runbook_url  = "https://github.com/sylviacoder/DimeFlo-Payment-SRE/blob/main/docs/runbook.md"

  # docs/slo.md and README: 99.9% of POST /transfers without a 5xx; 99% of transfer
  # requests under 300 ms; 30-day window. Scoped to transfers so health-check traffic
  # (/readyz every 5 s from the console) doesn't dilute the SLOs.
  availability_target   = 99.9
  availability_resource = "POST /transfers"
  latency_target        = 99
  latency_threshold_ms  = 300
  latency_resource      = "POST /transfers"
}
