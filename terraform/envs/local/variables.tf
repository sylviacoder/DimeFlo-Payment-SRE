variable "datadog_site" {
  description = "Datadog site, same value as DD_SITE in .env (e.g. datadoghq.com, datadoghq.eu). Set with TF_VAR_datadog_site."
  type        = string
  default     = "datadoghq.com"
}
