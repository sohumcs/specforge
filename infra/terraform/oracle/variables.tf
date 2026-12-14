variable "tenancy_ocid" {
  description = "Tenancy OCID (Profile -> Tenancy in the OCI console)."
  type        = string
}

variable "region" {
  description = "Home region of the tenancy. Always Free A1 instances can only be created there."
  type        = string
}

variable "config_file_profile" {
  description = "Profile in ~/.oci/config that holds your API signing key."
  type        = string
  default     = "DEFAULT"
}

variable "name" {
  description = "Prefix for every resource."
  type        = string
  default     = "specforge"
}

variable "ssh_public_key_path" {
  description = "Public key installed for the first login (Ansible bootstrap runs as 'ubuntu')."
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "ssh_ingress_cidrs" {
  description = <<-EOT
    Who may reach port 22. CD reaches the k3s API through an SSH tunnel from
    GitHub-hosted runners, whose addresses are not fixed, so the default is open;
    the host only accepts keys and fail2ban bans brute force (ADR-040).
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# --- Always Free guard rails -------------------------------------------------
# The free A1 allowance is 1,500 OCPU-hours + 9,000 GB-hours a month, i.e.
# 2 OCPU / 12 GB in total (checked 2026-12-14, docs/COSTS.md). Validation stops
# a typo from creating something billable.

variable "ocpus" {
  type    = number
  default = 2
  validation {
    condition     = var.ocpus >= 1 && var.ocpus <= 2
    error_message = "Always Free covers at most 2 A1 OCPUs."
  }
}

variable "memory_gb" {
  type    = number
  default = 12
  validation {
    condition     = var.memory_gb >= 6 && var.memory_gb <= 12
    error_message = "Always Free covers at most 12 GB of A1 memory (and the stack needs >= 6)."
  }
}

variable "boot_volume_gb" {
  type    = number
  default = 100
  validation {
    condition     = var.boot_volume_gb >= 50 && var.boot_volume_gb <= 200
    error_message = "Always Free block storage is 200 GB in total (boot + block)."
  }
}

variable "availability_domain_index" {
  description = "Try 1 or 2 if the first AD reports 'Out of host capacity' (see RUNBOOK)."
  type        = number
  default     = 0
}
