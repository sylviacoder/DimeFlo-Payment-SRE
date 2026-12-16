terraform {
  required_version = ">= 1.10"

  required_providers {
    datadog = {
      source  = "DataDog/datadog"
      version = "~> 4.34"
    }
  }

  # Local state for now (git-ignored). Move to the S3 backend used by envs/dev
  # before more than one person applies this.
}

# Credentials come only from the environment: DD_API_KEY and DD_APP_KEY,
# loaded from the git-ignored .env file. Never set api_key or app_key here.
provider "datadog" {
  api_url = "https://api.${var.datadog_site}/"
}
