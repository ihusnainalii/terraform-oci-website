# Central logs in OCI Logging (first 10 GB/month free). Search them in
# Console -> Observability & Management -> Logging -> Search, or `oci logging-search search-logs`.
#  - load balancer access + error logs (service logs)
#  - app VM files, shipped by the Oracle Cloud Agent's Custom Logs Monitoring plugin
#    (needs "use log-content" for the VMs' dynamic group - bootstrap/)
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "lb_id" { type = string }
variable "dynamic_group_id" { type = string }
variable "retention_days" {
  type    = number
  default = 30
}

resource "oci_logging_log_group" "this" {
  compartment_id = var.compartment_ocid
  display_name   = "three-tier-logs"
}

resource "oci_logging_log" "lb" {
  for_each           = toset(["access", "error"])
  log_group_id       = oci_logging_log_group.this.id
  display_name       = "lb-${each.key}"
  log_type           = "SERVICE"
  is_enabled         = true
  retention_duration = var.retention_days
  configuration {
    compartment_id = var.compartment_ocid
    source {
      category    = each.key
      resource    = var.lb_id
      service     = "loadbalancer"
      source_type = "OCISERVICE"
    }
  }
}

resource "oci_logging_log" "app" {
  log_group_id       = oci_logging_log_group.this.id
  display_name       = "app-vms"
  log_type           = "CUSTOM"
  is_enabled         = true
  retention_duration = var.retention_days
}

# Every record carries the file it came from (tailed_path), so one log holds all of them.
resource "oci_logging_unified_agent_configuration" "app" {
  compartment_id = var.compartment_ocid
  display_name   = "three-tier-app-logs"
  description    = "nginx, boot script and sign-up API logs from the app VMs"
  is_enabled     = true
  service_configuration {
    configuration_type = "LOGGING"
    sources {
      source_type = "LOG_TAIL"
      name        = "app_files"
      paths = [
        "/var/log/nginx/access.log",
        "/var/log/nginx/error.log",
        "/var/log/cloud-init-output.log",
        "/var/log/subscribe.log",
      ]
      parser {
        parser_type = "NONE"
      }
    }
    destination {
      log_object_id = oci_logging_log.app.id
    }
  }
  group_association {
    group_list = [var.dynamic_group_id]
  }
}

output "log_group_id" { value = oci_logging_log_group.this.id }
