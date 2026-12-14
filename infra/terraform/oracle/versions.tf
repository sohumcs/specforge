terraform {
  required_version = ">= 1.17.0"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 9.16"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  # State lives in OCI Object Storage (native backend, locking via a .lock object
  # written with If-None-Match). Values come from backend.hcl, which the
  # bootstrap config prints:  terraform init -backend-config=backend.hcl
  backend "oci" {}
}

provider "oci" {
  region              = var.region
  config_file_profile = var.config_file_profile
}
