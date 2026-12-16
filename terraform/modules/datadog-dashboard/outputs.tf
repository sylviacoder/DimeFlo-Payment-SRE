output "dashboard_id" {
  description = "Datadog dashboard ID."
  value       = datadog_dashboard.service.id
}

output "dashboard_url" {
  description = "Dashboard path, relative to your Datadog site (e.g. https://app.datadoghq.com)."
  value       = datadog_dashboard.service.url
}
