variable "datadog_site" {
  description = "Datadog site, same value as DD_SITE in .env (e.g. datadoghq.com, datadoghq.eu). Set with TF_VAR_datadog_site."
  type        = string
  default     = "datadoghq.com"
}

variable "alert_notify" {
  description = "Who gets SLO and duplicate alerts, in Datadog @-notation (e.g. \"@you@example.com\"). Set with TF_VAR_alert_notify in .env; never hardcode it."
  type        = string
}
