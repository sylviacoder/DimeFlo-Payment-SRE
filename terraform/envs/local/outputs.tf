output "dashboard_url" {
  description = "Open this on your Datadog site."
  value       = "https://app.${var.datadog_site}${module.payments_api_dashboard.dashboard_url}"
}
