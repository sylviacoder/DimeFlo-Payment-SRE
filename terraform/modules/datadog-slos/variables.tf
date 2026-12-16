variable "service" {
  description = "APM service name, as set by DD_SERVICE (e.g. payments-api)."
  type        = string
}

variable "env" {
  description = "Environment, as set by DD_ENV (e.g. local)."
  type        = string
}

variable "notify" {
  description = "Who gets alerted, in Datadog @-notation, e.g. \"@you@example.com\" or \"@slack-payments-alerts\". Several handles can be space-separated."
  type        = string

  validation {
    condition     = alltrue([for handle in split(" ", trimspace(var.notify)) : startswith(handle, "@")])
    error_message = "notify must be one or more Datadog handles starting with @, e.g. \"@you@example.com\"."
  }
}

variable "datadog_site" {
  description = "Datadog site (e.g. datadoghq.com), used to link alerts to the SLO page."
  type        = string
  default     = "datadoghq.com"
}

variable "runbook_url" {
  description = "URL of the runbook page. Alerts link to sections of it by anchor."
  type        = string
}

variable "apm_operation" {
  description = "Operation name of the service's top-level APM span. dd-trace names Express request spans express.request."
  type        = string
  default     = "express.request"
}

variable "availability_target" {
  description = "Availability SLO target in percent: requests that are not errors (5xx)."
  type        = number
  default     = 99.9
}

variable "availability_resource" {
  description = "APM resource the availability SLO covers, e.g. \"POST /transfers\". null covers the whole service (including health checks)."
  type        = string
  default     = null
}

variable "latency_target" {
  description = "Latency SLO target in percent: requests faster than latency_threshold_ms."
  type        = number
  default     = 99
}

variable "latency_threshold_ms" {
  description = "Latency SLO threshold in milliseconds."
  type        = number
  default     = 300
}

variable "latency_resource" {
  description = "APM resource the latency SLO covers, e.g. \"POST /transfers\". null covers the whole service."
  type        = string
  default     = null
}
