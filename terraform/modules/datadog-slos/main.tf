locals {
  scope = "service:${var.service},env:${var.env}"
  trace = "trace.${var.apm_operation}"

  # Trace metrics tag each resource as resource_name, normalised by Datadog:
  # lower case, spaces become underscores ("POST /transfers" -> post_/transfers).
  availability_scope = (var.availability_resource == null ? local.scope :
  "${local.scope},resource_name:${lower(replace(var.availability_resource, " ", "_"))}")
  availability_label = var.availability_resource == null ? var.service : var.availability_resource

  latency_scope = (var.latency_resource == null ? local.scope :
  "${local.scope},resource_name:${lower(replace(var.latency_resource, " ", "_"))}")
  latency_label = var.latency_resource == null ? var.service : var.latency_resource

  # APM latency is reported in seconds.
  latency_threshold_s = var.latency_threshold_ms / 1000

  tags = ["service:${var.service}", "env:${var.env}", "managed-by:terraform"]

  # Plain-English SLO statements, used in SLO descriptions and alert messages.
  summaries = {
    availability = "${var.availability_target}% of ${local.availability_label} requests succeed (no 5xx) over 30 days"
    latency      = "${var.latency_target}% of ${local.latency_label} requests complete in under ${var.latency_threshold_ms} ms over 30 days"
  }

  # One entry per SLO, used to build its burn-rate monitors.
  slos = {
    availability = {
      id      = datadog_service_level_objective.availability.id
      name    = datadog_service_level_objective.availability.name
      summary = local.summaries.availability
      anchor  = "availability-slo-burn-rate"
    }
    latency = {
      id      = datadog_service_level_objective.latency.id
      name    = datadog_service_level_objective.latency.name
      summary = local.summaries.latency
      anchor  = "latency-slo-burn-rate"
    }
  }

  # Multi-window burn-rate alerts for a 30-day SLO (Google SRE workbook):
  # fast burn pages quickly on a big incident, slow burn catches a steady leak.
  burn_windows = {
    fast = { long = "1h", short = "5m", threshold = 14.4, priority = 1, budget = "2% of the 30-day error budget in 1 hour" }
    slow = { long = "6h", short = "30m", threshold = 6, priority = 2, budget = "5% of the 30-day error budget in 6 hours" }
  }

  burn_alerts = {
    for pair in setproduct(keys(local.slos), keys(local.burn_windows)) :
    "${pair[0]}-${pair[1]}" => merge(local.slos[pair[0]], local.burn_windows[pair[1]], { speed = pair[1] })
  }
}

# Availability: good = hits - errors, bad = errors, so total = hits.
# Written as good/bad events: Datadog treats a separate "total events" query as legacy.
resource "datadog_service_level_objective" "availability" {
  name        = "${local.availability_label} availability (${var.env})"
  type        = "metric"
  description = "${local.summaries.availability}. Source: APM trace metrics. See docs/slo.md."
  tags        = local.tags

  thresholds {
    timeframe = "30d"
    target    = var.availability_target
  }

  sli_specification {
    count {
      good_events_formula = "hits - errors"
      bad_events_formula  = "errors"

      queries {
        metric_query {
          name  = "hits"
          query = "sum:${local.trace}.hits{${local.availability_scope}}.as_count()"
        }
      }

      queries {
        metric_query {
          name  = "errors"
          query = "sum:${local.trace}.errors{${local.availability_scope}}.as_count()"
        }
      }
    }
  }
}

# Latency: a request-based (metric) SLO using distribution threshold queries, which count
# each request as faster or slower than the threshold. This matches docs/slo.md ("99% of
# requests"); a time slice SLO would instead measure the share of minutes where p99 was fast.
# Needs percentiles enabled on the trace distribution metric in the Metrics Catalog.
resource "datadog_service_level_objective" "latency" {
  name        = "${local.latency_label} latency under ${var.latency_threshold_ms} ms (${var.env})"
  type        = "metric"
  description = "${local.summaries.latency}. Source: APM trace latency distribution. See docs/slo.md."
  tags        = local.tags

  thresholds {
    timeframe = "30d"
    target    = var.latency_target
  }

  sli_specification {
    count {
      good_events_formula = "fast"
      bad_events_formula  = "slow"

      queries {
        metric_query {
          name  = "fast"
          query = "count(v: v<=${local.latency_threshold_s}):${local.trace}{${local.latency_scope}}.as_count()"
        }
      }

      queries {
        metric_query {
          name  = "slow"
          query = "count(v: v>${local.latency_threshold_s}):${local.trace}{${local.latency_scope}}.as_count()"
        }
      }
    }
  }
}

# Burn-rate monitors: fast and slow for each SLO.
resource "datadog_monitor" "burn_rate" {
  for_each = local.burn_alerts

  name     = "[${upper(var.env)}] ${each.value.name}: ${each.value.speed} error budget burn"
  type     = "slo alert"
  priority = each.value.priority
  tags     = local.tags

  query = "burn_rate(\"${each.value.id}\").over(\"30d\").long_window(\"${each.value.long}\").short_window(\"${each.value.short}\") > ${each.value.threshold}"

  monitor_thresholds {
    critical = each.value.threshold
  }

  # Separate alert and recovery text, so a recovery email never reads like a new problem.
  message = <<-EOT
    {{#is_alert}}
    **What's wrong:** ${each.value.name} is burning its error budget at {{value}}x the sustainable rate (alert above ${each.value.threshold}x, over ${each.value.long} and confirmed over the last ${each.value.short}). At this rate it uses ${each.value.budget}.

    **Current burn rate:** {{value}}x (threshold {{threshold}}x)
    {{/is_alert}}
    {{#is_recovery}}
    **Resolved:** ${each.value.name} is no longer burning its error budget above ${each.value.threshold}x: the last ${each.value.short} is back under the threshold. The ${each.value.long} window can stay high for a while; that's expected. Check the SLO page for how much budget was used.
    {{/is_recovery}}

    **SLO:** ${each.value.summary}.
    **SLO status:** https://app.${var.datadog_site}/slo?slo_id=${each.value.id}
    **Runbook:** ${var.runbook_url}#${each.value.anchor}

    ${var.notify}
  EOT
}

# Duplicate transfers: the correctness SLO has no error budget, so any duplicate alerts.
# default_zero() turns "no data" into 0 so the monitor resolves once duplicates stop.
resource "datadog_monitor" "duplicate_transfers" {
  name                = "[${upper(var.env)}] ${var.service}: duplicate transfer created"
  type                = "metric alert"
  priority            = 1
  tags                = local.tags
  require_full_window = false

  query = "sum(last_5m):default_zero(sum:dimeflo.transfers.duplicate{${local.scope}}.as_count()) > 0"

  monitor_thresholds {
    critical = 0
  }

  message = <<-EOT
    {{#is_alert}}
    **What's wrong:** ${var.service} applied a payment twice: a transfer was created with a client reference that was already used. A customer has been charged twice.

    **Current value:** {{value}} duplicate transfer(s) in the last 5 minutes (allowed: 0)
    {{/is_alert}}
    {{#is_recovery}}
    **Resolved:** no new duplicate transfers in the last 5 minutes. **The duplicates already created are still there:** reconcile them using the runbook before closing the incident.
    {{/is_recovery}}

    **SLO:** Correctness: every payment is applied exactly once, zero duplicate transfers, no error budget (docs/slo.md).
    **Runbook:** ${var.runbook_url}#duplicate-transfers

    ${var.notify}
  EOT
}
