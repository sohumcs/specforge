variable "region" {
  description = "AWS region. AWS Academy Learner Lab only allows us-east-1 and us-west-2."
  type        = string
  default     = "us-east-1"
}

variable "aws_profile" {
  description = "Profile in ~/.aws/credentials."
  type        = string
  default     = "default"
}

variable "name" {
  type    = string
  default = "specforge"
}

variable "learner_lab" {
  description = <<-EOT
    true for an AWS Academy Learner Lab account (this project's account): no IAM
    role creation (uses the lab's LabInstanceProfile), no AWS Budgets (the lab
    has its own credit cap), and EC2 sizes nano..large only.
  EOT
  type        = bool
  default     = false
}

variable "instance_type" {
  description = <<-EOT
    Normal accounts: must be free-tier eligible (checked 2026-11-26, COSTS.md).
    Learner Lab: any general-purpose/compute type up to "large" (lab credits).
    The default has 8 GB, enough for k3s + the full stack with both ML models;
    the 2 GB types are allowed but too small for the worker's models.
  EOT
  type        = string
  default     = "m7i-flex.large"
  validation {
    condition = contains(
      ["t3.micro", "t3.small", "t4g.micro", "t4g.small", "c7i-flex.large", "m7i-flex.large"],
      var.instance_type
      ) || (
      var.learner_lab && can(regex("^(t3|t3a|m5|m6i|m7i|m7i-flex|c5|c6i|c7i-flex)\\.(nano|micro|small|medium|large)$", var.instance_type))
    )
    error_message = "Only free-tier-eligible types (or, with learner_lab = true, types up to size large) are allowed."
  }
}

variable "root_volume_gb" {
  type    = number
  default = 30
  validation {
    condition     = var.root_volume_gb >= 20 && var.root_volume_gb <= 30
    error_message = "The EBS free tier is 30 GB."
  }
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "ssh_ingress_cidrs" {
  description = "Who may SSH in. Set this to your own IP (x.x.x.x/32) for an interview demo."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "public_hostname" {
  description = "A DuckDNS subdomain for this environment (a second one, so Target A keeps its own)."
  type        = string
  default     = "specforge-sohum-aws.duckdns.org"
}

variable "alert_email" {
  description = "Receives the budget and CloudWatch alarm e-mails (confirm the SNS subscription mail)."
  type        = string
}

variable "budget_limit_usd" {
  type    = string
  default = "1"
}

variable "enable_budget" {
  description = "AWS Budgets is not available in AWS Academy Learner Lab accounts; set false there (the lab has its own spend cap)."
  type        = bool
  default     = true
}

variable "existing_instance_profile" {
  description = <<-EOT
    Learner Lab accounts cannot create IAM roles. Set this to "LabInstanceProfile"
    to use the lab's pre-made profile instead of the least-privilege role below.
  EOT
  type        = string
  default     = ""
}

variable "log_retention_days" {
  type    = number
  default = 3
}
