resource "local_file" "inventory" {
  filename        = "${path.module}/../../ansible/inventory/aws.ini"
  file_permission = "0644"
  content = templatefile("${path.module}/templates/inventory.ini.tftpl", {
    public_ip       = aws_eip.vm.public_ip
    public_hostname = var.public_hostname
    bucket          = aws_s3_bucket.backups.bucket
    region          = var.region
  })
}

output "public_ip" {
  value = aws_eip.vm.public_ip
}

output "ssh_bootstrap" {
  value = "ssh ubuntu@${aws_eip.vm.public_ip}"
}

output "url" {
  value = "https://${var.public_hostname}"
}

output "backup_bucket" {
  value = aws_s3_bucket.backups.bucket
}

output "cloudwatch_dashboard" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.this.dashboard_name}"
}
