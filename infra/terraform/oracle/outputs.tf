locals {
  public_ip = oci_core_instance.vm.public_ip
}

# Ansible inventory, written next to the playbooks (git-ignored).
resource "local_file" "inventory" {
  filename        = "${path.module}/../../ansible/inventory/oracle.ini"
  file_permission = "0644"
  content = templatefile("${path.module}/templates/inventory.ini.tftpl", {
    public_ip      = local.public_ip
    backup_bucket  = oci_objectstorage_bucket.backups.name
    os_namespace   = data.oci_objectstorage_namespace.this.namespace
    region         = var.region
    compartment_id = local.compartment_id
  })
}

output "public_ip" {
  value = local.public_ip
}

output "ssh_bootstrap" {
  description = "First login (before Ansible creates the admin user)."
  value       = "ssh ubuntu@${local.public_ip}"
}

output "backup_bucket" {
  value = oci_objectstorage_bucket.backups.name
}

output "object_storage_namespace" {
  value = data.oci_objectstorage_namespace.this.namespace
}

output "compartment_id" {
  value = local.compartment_id
}
