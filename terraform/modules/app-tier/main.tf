# Auto-scaled app VMs: instance configuration (template) -> instance pool across 3 fault domains
# -> CPU autoscaling. Each VM runs nginx (pages from the private bucket via a pre-authenticated request)
# and the sign-up API (cloud-init.sh.tftpl + app/subscribe.py), registered in the LB backend set.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "region" { type = string }
variable "compartment_ocid" { type = string }
variable "availability_domain" { type = string }
variable "subnet_id" { type = string }
variable "nsg_id" { type = string }
variable "lb_subnet_cidr" { type = string }
variable "lb_id" { type = string }
variable "backend_set_name" { type = string }
variable "shape" { type = string }
variable "max_size" { type = number }
variable "ssh_public_key" { type = string }
variable "db_host" { type = string }
variable "db_secret_id" { type = string }
variable "site_namespace" { type = string }
variable "site_bucket" { type = string }
variable "site_par_expires" { type = string }

data "oci_core_images" "ol9" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Oracle Linux"
  operating_system_version = "9"
  shape                    = var.shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

# Read-only, objects only (no listing). nginx proxies to it, so the bucket itself stays private.
resource "oci_objectstorage_preauthrequest" "site" {
  namespace    = var.site_namespace
  bucket       = var.site_bucket
  name         = "app-vms-read-site"
  access_type  = "AnyObjectRead"
  time_expires = var.site_par_expires
}

resource "oci_core_instance_configuration" "app" {
  compartment_id = var.compartment_ocid
  display_name   = "app-config"
  lifecycle {
    create_before_destroy = true # the pool must switch to the new template before the old one can be deleted
  }
  instance_details {
    instance_type = "compute"
    launch_details {
      compartment_id = var.compartment_ocid
      shape          = var.shape
      dynamic "shape_config" { # only Flex shapes take a size; fixed shapes (E2.1.Micro) don't
        for_each = strcontains(var.shape, "Flex") ? [1] : []
        content {
          ocpus         = 1
          memory_in_gbs = 6
        }
      }
      create_vnic_details {
        assign_public_ip = false
        nsg_ids          = [var.nsg_id]
      }
      source_details {
        source_type = "image"
        image_id    = data.oci_core_images.ol9.images[0].id
      }
      metadata = {
        ssh_authorized_keys = var.ssh_public_key
        user_data = base64encode(templatefile("${path.module}/cloud-init.sh.tftpl", {
          app_py         = file("${path.module}/app/subscribe.py")
          db_host        = var.db_host
          db_secret_id   = var.db_secret_id
          region         = var.region
          lb_subnet_cidr = var.lb_subnet_cidr
          site_url       = trimsuffix(oci_objectstorage_preauthrequest.site.full_path, "/")
        }))
      }
      agent_config {
        plugins_config {
          name          = "Bastion"
          desired_state = "ENABLED"
        }
        plugins_config { # ships log files to OCI Logging (modules/logging)
          name          = "Custom Logs Monitoring"
          desired_state = "ENABLED"
        }
      }
    }
  }
}

resource "oci_core_instance_pool" "app" {
  compartment_id            = var.compartment_ocid
  display_name              = "app-pool"
  instance_configuration_id = oci_core_instance_configuration.app.id
  size                      = 2
  placement_configurations {
    availability_domain = var.availability_domain
    primary_subnet_id   = var.subnet_id
    fault_domains       = ["FAULT-DOMAIN-1", "FAULT-DOMAIN-2", "FAULT-DOMAIN-3"]
  }
  load_balancers {
    load_balancer_id = var.lb_id
    backend_set_name = var.backend_set_name
    port             = 80
    vnic_selection   = "PrimaryVnic"
  }
  lifecycle {
    ignore_changes = [size] # autoscaling owns the size after creation
  }
}

resource "oci_autoscaling_auto_scaling_configuration" "app" {
  compartment_id       = var.compartment_ocid
  display_name         = "app-autoscaling"
  cool_down_in_seconds = 300
  auto_scaling_resources {
    id   = oci_core_instance_pool.app.id
    type = "instancePool"
  }
  policies {
    policy_type  = "threshold"
    display_name = "cpu"
    capacity {
      initial = 2
      min     = 1 # must be below max; Always Free micro limit is 2
      max     = var.max_size
    }
    rules {
      display_name = "scale-out"
      action {
        type  = "CHANGE_COUNT_BY"
        value = 1
      }
      metric {
        metric_type = "CPU_UTILIZATION"
        threshold {
          operator = "GT"
          value    = 70
        }
      }
    }
    rules {
      display_name = "scale-in"
      action {
        type  = "CHANGE_COUNT_BY"
        value = -1
      }
      metric {
        metric_type = "CPU_UTILIZATION"
        threshold {
          operator = "LT"
          value    = 20
        }
      }
    }
  }
}
