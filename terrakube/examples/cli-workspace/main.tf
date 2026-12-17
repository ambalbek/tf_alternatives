# Minimal CLI-driven workspace for the first remote plan. [docs: CLI-driven Workflow]
# Replace ORG with your organization name and API_HOST with the API hostname, then:
#   terraform login API_HOST
#   terraform init
#   terraform plan
terraform {
  cloud {
    hostname     = "API_HOST"
    organization = "ORG"
    workspaces {
      name = "smoke"
    }
  }
  required_providers {
    random = {
      source = "hashicorp/random"
    }
  }
}

resource "random_string" "smoke" {
  length  = 16
  special = false
}

output "value" {
  value = random_string.smoke.result
}
