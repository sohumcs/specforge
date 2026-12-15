locals {
  # Graviton (t4g) is arm64, everything else amd64; the images are multi-arch.
  arch = startswith(var.instance_type, "t4g.") ? "arm64" : "amd64"
}

# Canonical publishes the current Ubuntu 24.04 AMI per region in SSM.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/${local.arch}/hvm/ebs-gp3/ami-id"
}

resource "aws_key_pair" "admin" {
  key_name   = "${var.name}-admin"
  public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

resource "aws_instance" "vm" {
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.vm.id]
  key_name               = aws_key_pair.admin.key_name
  iam_instance_profile   = local.instance_profile

  # Credits-mode instances can burst without surprise charges on "unlimited".
  dynamic "credit_specification" {
    for_each = startswith(var.instance_type, "t") ? [1] : []
    content {
      cpu_credits = "standard"
    }
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 2          # pods (one extra hop) can reach it for S3 backups
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
  }

  monitoring = false # detailed monitoring costs extra; 5-minute basic metrics are free

  tags = { Name = "${var.name}-vm" }

  lifecycle {
    ignore_changes = [ami] # a newer AMI must not replace a running demo
  }
}

resource "aws_eip" "vm" {
  domain   = "vpc"
  instance = aws_instance.vm.id
  tags     = { Name = "${var.name}-eip" }
  # Billed $0.005/h whether attached or not: `make aws-down` releases it.
}
