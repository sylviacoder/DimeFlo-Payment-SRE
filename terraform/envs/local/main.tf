module "payments_api_dashboard" {
  source = "../../modules/datadog-dashboard"

  service = "payments-api"
  env     = "local"

  # docs/slo.md: 99% of transfer requests complete in under 300 ms.
  latency_resource = "POST /transfers"
}
