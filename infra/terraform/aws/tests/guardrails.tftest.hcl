# `terraform test` with a mocked AWS provider: no credentials, no resources.
# Proves the cost guard rails and the Learner Lab switch behave as documented.

mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}

mock_provider "local" {}

variables {
  alert_email         = "alerts@example.com"
  ssh_public_key_path = "./tests/fixtures/id_test.pub"
}

run "normal_account_creates_iam_and_budget" {
  command = plan
  assert {
    condition     = length(aws_iam_role.vm) == 1 && length(aws_budgets_budget.monthly) == 1
    error_message = "A normal account must get the least-privilege role and the $1 budget."
  }
}

run "learner_lab_uses_lab_profile_and_skips_budget" {
  command = plan
  variables {
    learner_lab   = true
    instance_type = "t3.large"
  }
  assert {
    condition     = length(aws_iam_role.vm) == 0 && aws_instance.vm.iam_instance_profile == "LabInstanceProfile"
    error_message = "Learner Lab must use LabInstanceProfile and create no IAM role."
  }
  assert {
    condition     = length(aws_budgets_budget.monthly) == 0
    error_message = "Learner Lab cannot create AWS Budgets."
  }
}

run "normal_account_rejects_non_free_tier_type" {
  command = plan
  variables {
    instance_type = "t3.large"
  }
  expect_failures = [var.instance_type]
}

run "learner_lab_rejects_sizes_above_large" {
  command = plan
  variables {
    learner_lab   = true
    instance_type = "m5.xlarge"
  }
  expect_failures = [var.instance_type]
}

run "root_volume_capped_at_free_tier" {
  command = plan
  variables {
    root_volume_gb = 50
  }
  expect_failures = [var.root_volume_gb]
}
