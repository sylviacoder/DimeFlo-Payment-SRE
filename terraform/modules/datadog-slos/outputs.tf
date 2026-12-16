output "slo_ids" {
  description = "SLO IDs by name (availability, latency)."
  value = {
    availability = datadog_service_level_objective.availability.id
    latency      = datadog_service_level_objective.latency.id
  }
}

output "monitor_ids" {
  description = "Monitor IDs: burn-rate monitors by <slo>-<speed>, plus duplicate_transfers."
  value = merge(
    { for key, monitor in datadog_monitor.burn_rate : key => monitor.id },
    { duplicate_transfers = datadog_monitor.duplicate_transfers.id },
  )
}
