variable "service" {
  description = "APM service name, as set by DD_SERVICE (e.g. payments-api)."
  type        = string
}

variable "env" {
  description = "Environment, as set by DD_ENV (e.g. local)."
  type        = string
}

variable "apm_operation" {
  description = "Operation name of the service's top-level APM span. dd-trace names Express request spans express.request."
  type        = string
  default     = "express.request"
}

variable "latency_resource" {
  description = "APM resource the latency SLO covers, e.g. \"POST /transfers\". null graphs latency for the whole service."
  type        = string
  default     = null
}

variable "latency_slo_ms" {
  description = "Latency SLO threshold in milliseconds, drawn as a marker on the p99 latency graph (docs/slo.md)."
  type        = number
  default     = 300
}
