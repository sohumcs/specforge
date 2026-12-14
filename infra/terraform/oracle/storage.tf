# Backups: nightly pg_dump objects land here (k8s CronJob + rclone). The VM
# authenticates as an *instance principal*, so no static key exists anywhere.

data "oci_objectstorage_namespace" "this" {
  compartment_id = var.tenancy_ocid
}

resource "oci_objectstorage_bucket" "backups" {
  compartment_id = local.compartment_id
  namespace      = data.oci_objectstorage_namespace.this.namespace
  name           = "${var.name}-backups"
  access_type    = "NoPublicAccess"
  versioning     = "Disabled"
  # Retention is enforced by the backup job (rclone delete --min-age), which
  # avoids granting the Object Storage service its own lifecycle policy.
}

resource "oci_identity_dynamic_group" "vm" {
  compartment_id = var.tenancy_ocid
  name           = "${var.name}-vm"
  description    = "The SPECForge VM, for instance-principal access to the backup bucket"
  matching_rule  = "ALL {instance.id = '${oci_core_instance.vm.id}'}"
}

resource "oci_identity_policy" "vm_backups" {
  compartment_id = local.compartment_id
  name           = "${var.name}-vm-backups"
  description    = "Least privilege: the VM may only read/write objects in the backup bucket"
  statements = [
    "Allow dynamic-group ${oci_identity_dynamic_group.vm.name} to read buckets in compartment id ${local.compartment_id} where target.bucket.name = '${oci_objectstorage_bucket.backups.name}'",
    "Allow dynamic-group ${oci_identity_dynamic_group.vm.name} to manage objects in compartment id ${local.compartment_id} where target.bucket.name = '${oci_objectstorage_bucket.backups.name}'",
  ]
}
