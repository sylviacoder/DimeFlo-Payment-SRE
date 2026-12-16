locals {
  # Tag filter shared by every query: APM trace metrics and the DogStatsD counters
  # (dd-trace tags custom metrics with the service and env it runs as).
  scope = "{service:${var.service},env:${var.env}}"
  trace = "trace.${var.apm_operation}"

  # Trace metrics tag each resource as resource_name, normalised by Datadog:
  # lower case, spaces become underscores ("POST /transfers" -> post_/transfers).
  latency_scope = (var.latency_resource == null ? local.scope :
  "{service:${var.service},env:${var.env},resource_name:${lower(replace(var.latency_resource, " ", "_"))}}")
  latency_label = var.latency_resource == null ? "" : " ${var.latency_resource}"
}

resource "datadog_dashboard" "service" {
  title       = "${var.service} (${var.env})"
  description = "Golden signals and transfer correctness for ${var.service} in ${var.env}. Managed by Terraform: edit terraform/modules/datadog-dashboard, not the UI."
  layout_type = "ordered"
  reflow_type = "auto"

  widget {
    timeseries_definition {
      title       = "Request rate (req/s)"
      show_legend = false

      request {
        display_type = "line"

        formula {
          formula_expression = "hits"
          alias              = "requests/s"
        }

        query {
          metric_query {
            name  = "hits"
            query = "sum:${local.trace}.hits${local.scope}.as_rate()"
          }
        }
      }
    }
  }

  widget {
    timeseries_definition {
      title       = "Error rate (%)"
      show_legend = false

      request {
        display_type = "line"

        formula {
          formula_expression = "100 * errors / hits"
          alias              = "error %"
        }

        query {
          metric_query {
            name  = "errors"
            query = "sum:${local.trace}.errors${local.scope}.as_count()"
          }
        }

        query {
          metric_query {
            name  = "hits"
            query = "sum:${local.trace}.hits${local.scope}.as_count()"
          }
        }
      }
    }
  }

  widget {
    timeseries_definition {
      title       = "p99 latency${local.latency_label} (SLO: ${var.latency_slo_ms} ms)"
      show_legend = false

      request {
        display_type = "line"

        formula {
          formula_expression = "p99"
          alias              = "p99 latency"
        }

        query {
          metric_query {
            name  = "p99"
            query = "p99:${local.trace}${local.latency_scope}"
          }
        }
      }

      # APM latency is reported in seconds, so the marker is the SLO in seconds.
      marker {
        value        = "y = ${var.latency_slo_ms / 1000}"
        display_type = "error dashed"
        label        = "SLO ${var.latency_slo_ms} ms"
      }
    }
  }

  widget {
    timeseries_definition {
      title       = "Transfers created"
      show_legend = false

      request {
        display_type = "bars"

        formula {
          formula_expression = "created"
          alias              = "transfers"
        }

        query {
          metric_query {
            name  = "created"
            query = "sum:dimeflo.transfers.created${local.scope}.as_count()"
          }
        }
      }
    }
  }

  widget {
    query_value_definition {
      title     = "Duplicate transfers (must be 0)"
      autoscale = false
      precision = 0

      request {
        formula {
          formula_expression = "default_zero(duplicates)"
        }

        # Colour rules go on the request: the query value tile ignores conditional_formats
        # inside formula (that form is for table columns).
        # Correctness SLO has no error budget: any duplicate is an incident (docs/slo.md).
        conditional_formats {
          comparator = ">"
          value      = 0
          palette    = "white_on_red"
        }

        conditional_formats {
          comparator = "<="
          value      = 0
          palette    = "white_on_green"
        }

        query {
          metric_query {
            name       = "duplicates"
            query      = "sum:dimeflo.transfers.duplicate${local.scope}.as_count()"
            aggregator = "sum"
          }
        }
      }
    }
  }
}
