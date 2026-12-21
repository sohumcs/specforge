# One-time bootstrap: the Object Storage bucket that holds the main stack's
# Terraform state (ADR-038).
#
# This tiny config keeps its own state locally on purpose: the bucket can't
# store the state of the thing that creates it. Losing this local state is
# harmless; the bucket keeps existing and can be re-imported with
#   terraform import oci_objectstorage_bucket.tfstate n/<namespace>/b/<bucket>
#
#   cd infra/terraform/oracle/bootstrap
#   terraform init && terraform apply -var tenancy_ocid=... -var region=...

terraform {
  required_version = ">= 1.17.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 10.0"
    }
  }
}

provider "oci" {
  region              = var.region
  config_file_profile = var.config_file_profile
}

variable "tenancy_ocid" {
  description = "Tenancy OCID (Profile -> Tenancy in the OCI console)."
  type        = string
}

variable "region" {
  description = "Home region, e.g. ap-mumbai-1. Always Free A1 capacity only exists there."
  type        = string
}

variable "config_file_profile" {
  description = "Profile in ~/.oci/config holding your API signing key."
  type        = string
  default     = "DEFAULT"
}

variable "bucket_name" {
  type    = string
  default = "specforge-tfstate"
}

data "oci_objectstorage_namespace" "this" {
  compartment_id = var.tenancy_ocid
}

resource "oci_objectstorage_bucket" "tfstate" {
  compartment_id = var.tenancy_ocid
  namespace      = data.oci_objectstorage_namespace.this.namespace
  name           = var.bucket_name
  access_type    = "NoPublicAccess"
  # Every state write is kept as a version, so a bad apply can be rolled back.
  versioning = "Enabled"
}

output "backend_hcl" {
  description = "Paste into infra/terraform/oracle/backend.hcl"
  value       = <<-EOT
    bucket              = "${oci_objectstorage_bucket.tfstate.name}"
    namespace           = "${data.oci_objectstorage_namespace.this.namespace}"
    region              = "${var.region}"
    key                 = "oracle/terraform.tfstate"
    config_file_profile = "${var.config_file_profile}"
  EOT
}
