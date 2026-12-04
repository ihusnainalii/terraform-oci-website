# Optional OCI DNS zone with apex + www A records pointing at the load balancer.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "domain_name" { type = string } # "" = no zone
variable "lb_ip" { type = string }

resource "oci_dns_zone" "site" {
  count          = var.domain_name == "" ? 0 : 1
  compartment_id = var.compartment_ocid
  name           = var.domain_name
  zone_type      = "PRIMARY"
}

resource "oci_dns_rrset" "a" {
  for_each        = var.domain_name == "" ? toset([]) : toset([var.domain_name, "www.${var.domain_name}"])
  zone_name_or_id = oci_dns_zone.site[0].id
  compartment_id  = var.compartment_ocid
  domain          = each.value
  rtype           = "A"
  items {
    domain = each.value
    rtype  = "A"
    rdata  = var.lb_ip
    ttl    = 300
  }
}

output "nameservers" {
  description = "Set these as NS1-NS4 at the domain registrar"
  value       = var.domain_name == "" ? [] : [for ns in oci_dns_zone.site[0].nameservers : trimsuffix(ns.hostname, ".")]
}
