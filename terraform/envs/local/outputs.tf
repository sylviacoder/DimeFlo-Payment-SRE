output "dashboard_url" {
  description = "Open this on your Datadog site."
  value       = "https://app.${var.datadog_site}${module.payments_api_dashboard.dashboard_url}"
}

output "slo_ids" {
  description = "Availability and latency SLO IDs."
  value       = module.payments_api_slos.slo_ids
}

output "monitor_ids" {
  description = "Burn-rate and duplicate-transfer monitor IDs."
  value       = module.payments_api_slos.monitor_ids
}
