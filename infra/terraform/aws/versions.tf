# Target B: the resume's exact AWS stack, run on demand (ADR-009, ADR-046).
#   make aws-up    # terraform apply + Ansible + deploy the app
#   make aws-down  # terraform destroy (same day!)
#
# State is local on purpose: this environment lives for hours, is destroyed
# the same day, and every resource carries Project=specforge so anything left
# behind is easy to find (docs/AWS.md "If state is lost").

terraform {
  required_version = ">= 1.17.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  default_tags {
    tags = {
      Project   = "specforge"
      ManagedBy = "terraform"
      Lifetime  = "on-demand: destroy the same day"
    }
  }
}
