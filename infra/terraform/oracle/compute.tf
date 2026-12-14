# The single always-on VM: Ampere A1 (arm64), Ubuntu 24.04, single-node k3s.

data "oci_identity_availability_domains" "this" {
  compartment_id = var.tenancy_ocid
}

data "oci_core_images" "ubuntu" {
  compartment_id           = local.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

resource "oci_core_instance" "vm" {
  compartment_id      = local.compartment_id
  availability_domain = data.oci_identity_availability_domains.this.availability_domains[var.availability_domain_index].name
  display_name        = "${var.name}-vm"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_gb
  }

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu.images[0].id
    boot_volume_size_in_gbs = var.boot_volume_gb
  }

  create_vnic_details {
    subnet_id = oci_core_subnet.public.id
    # Ephemeral public IP: it survives stop/start and reboots and is only
    # released if the instance is terminated. DuckDNS is updated by a timer on
    # the host, so a new IP after a rebuild needs no manual DNS change (ADR-039).
    assign_public_ip = true
    hostname_label   = "vm"
  }

  metadata = {
    ssh_authorized_keys = trimspace(file(pathexpand(var.ssh_public_key_path)))
  }

  agent_config {
    # Instance metrics in the OCI console; free.
    is_monitoring_disabled = false
  }

  lifecycle {
    # A newer Ubuntu image must never replace the running server; the OS is
    # patched in place by unattended-upgrades (Ansible).
    ignore_changes = [source_details[0].source_id, metadata]
  }
}
