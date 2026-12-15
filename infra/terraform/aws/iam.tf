# Least-privilege instance role: CloudWatch agent (metrics + logs) and
# read/write on the one backup bucket. Skipped in Learner Lab accounts, which
# can't create IAM and provide "LabInstanceProfile" instead.

locals {
  existing_profile = var.learner_lab ? "LabInstanceProfile" : var.existing_instance_profile
  create_iam       = local.existing_profile == ""
  instance_profile = local.create_iam ? aws_iam_instance_profile.vm[0].name : local.existing_profile
}

data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "vm" {
  count              = local.create_iam ? 1 : 0
  name               = "${var.name}-vm"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy_attachment" "cloudwatch_agent" {
  count      = local.create_iam ? 1 : 0
  role       = aws_iam_role.vm[0].name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "backups" {
  statement {
    sid       = "ListTheBackupBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.backups.arn]
  }
  statement {
    sid       = "ReadWriteBackupObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.backups.arn}/*"]
  }
}

resource "aws_iam_role_policy" "backups" {
  count  = local.create_iam ? 1 : 0
  name   = "backup-bucket-only"
  role   = aws_iam_role.vm[0].id
  policy = data.aws_iam_policy_document.backups.json
}

resource "aws_iam_instance_profile" "vm" {
  count = local.create_iam ? 1 : 0
  name  = "${var.name}-vm"
  role  = aws_iam_role.vm[0].name
}
